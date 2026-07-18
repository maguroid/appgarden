import Foundation

public struct StoredApp: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let icon: String
    public let versionID: String
    public let entrypointURL: URL
    public let dataDirectoryURL: URL
}

public struct AppCandidate: Sendable, Equatable {
    public let appID: String
    public let candidateID: String
    public let versionID: String
    public let directoryURL: URL
}

public actor AppArtifactStore {
    public enum StoreError: LocalizedError, Sendable, Equatable {
        case invalidIdentifier(String)
        case missingManifest
        case invalidManifest(String)
        case invalidEntrypoint(String)
        case unsafeArtifact(String)
        case artifactTooLarge(Int64)
        case versionAlreadyExists(String)

        public var errorDescription: String? {
            switch self {
            case .invalidIdentifier(let value): "不正なアプリ識別子です: \(value)"
            case .missingManifest: "候補に appgarden.json がありません。"
            case .invalidManifest(let detail): "appgarden.json が不正です: \(detail)"
            case .invalidEntrypoint(let detail): "entrypoint が不正です: \(detail)"
            case .unsafeArtifact(let detail): "候補に安全でないファイルがあります: \(detail)"
            case .artifactTooLarge(let size): "候補のサイズが上限を超えています（\(size) bytes）。"
            case .versionAlreadyExists(let value): "同じversionは既に格納されています: \(value)"
            }
        }
    }

    private struct CurrentPointer: Codable {
        let appId: String
        let versionId: String
    }

    private struct ManifestProjection {
        let id: String
        let name: String
        let icon: String
        let entrypoint: String
        let version: String
    }

    public let rootURL: URL
    private let maximumArtifactBytes: Int64
    private let fileManager: FileManager

    public init(
        rootURL: URL = AppArtifactStore.defaultRootURL(),
        maximumArtifactBytes: Int64 = 5 * 1_024 * 1_024,
        fileManager: FileManager = .default
    ) {
        self.rootURL = rootURL
        self.maximumArtifactBytes = maximumArtifactBytes
        self.fileManager = fileManager
    }

    public static func defaultRootURL(fileManager: FileManager = .default) -> URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Appgarden/apps", isDirectory: true)
    }

    public func prepare() throws {
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    public func makeCandidate(appID: String, copying current: StoredApp? = nil) throws -> AppCandidate {
        try prepare()
        try validateIdentifier(appID)
        let candidateID = UUID().uuidString.lowercased()
        let versionID = candidateID
        let appRoot = rootURL.appendingPathComponent(appID, isDirectory: true)
        let candidate = appRoot.appendingPathComponent("candidates/\(candidateID)", isDirectory: true)
        try fileManager.createDirectory(at: candidate, withIntermediateDirectories: true)
        try fileManager.createDirectory(
            at: appRoot.appendingPathComponent("data", isDirectory: true),
            withIntermediateDirectories: true
        )
        if let current {
            let source = current.entrypointURL.deletingLastPathComponent()
            for item in try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                try fileManager.copyItem(at: item, to: candidate.appendingPathComponent(item.lastPathComponent))
            }
        }
        return AppCandidate(appID: appID, candidateID: candidateID, versionID: versionID, directoryURL: candidate)
    }

    public func promote(_ candidate: AppCandidate) throws -> StoredApp {
        let projection = try validate(candidate)
        let appRoot = rootURL.appendingPathComponent(candidate.appID, isDirectory: true)
        let versions = appRoot.appendingPathComponent("versions", isDirectory: true)
        let manifests = appRoot.appendingPathComponent("manifest", isDirectory: true)
        try fileManager.createDirectory(at: versions, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: manifests, withIntermediateDirectories: true)
        let destination = versions.appendingPathComponent(candidate.versionID, isDirectory: true)
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw StoreError.versionAlreadyExists(candidate.versionID)
        }
        let temporary = versions.appendingPathComponent(".tmp-\(candidate.candidateID)", isDirectory: true)
        try fileManager.copyItem(at: candidate.directoryURL, to: temporary)
        try fileManager.moveItem(at: temporary, to: destination)

        let pointer = CurrentPointer(appId: candidate.appID, versionId: candidate.versionID)
        let pointerData = try JSONEncoder().encode(pointer)
        try pointerData.write(to: manifests.appendingPathComponent("current.json"), options: .atomic)
        try? fileManager.removeItem(at: candidate.directoryURL)
        return storedApp(projection: projection, appRoot: appRoot, versionID: candidate.versionID)
    }

    public func discard(_ candidate: AppCandidate) {
        try? fileManager.removeItem(at: candidate.directoryURL)
    }

    public func listApps() throws -> [StoredApp] {
        try prepare()
        return try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).compactMap { appRoot in
            let pointerURL = appRoot.appendingPathComponent("manifest/current.json")
            guard let data = try? Data(contentsOf: pointerURL),
                  let pointer = try? JSONDecoder().decode(CurrentPointer.self, from: data),
                  pointer.appId == appRoot.lastPathComponent else { return nil }
            do {
                try validateIdentifier(pointer.appId)
                try validateIdentifier(pointer.versionId)
            } catch { return nil }
            let version = appRoot.appendingPathComponent("versions/\(pointer.versionId)", isDirectory: true)
            let resolvedVersion = version.resolvingSymlinksInPath().standardizedFileURL
            let resolvedAppRoot = appRoot.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedVersion.path.hasPrefix(resolvedAppRoot.path + "/"),
                  let projection = try? readManifest(at: version.appendingPathComponent("appgarden.json")),
                  projection.id == pointer.appId,
                  projection.version == pointer.versionId,
                  projection.entrypoint == "index.html" else { return nil }
            let entrypoint = version.appendingPathComponent(projection.entrypoint)
            guard let values = try? entrypoint.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else { return nil }
            return storedApp(projection: projection, appRoot: appRoot, versionID: pointer.versionId)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func ensureSeedApp(appID: String, manifestData: Data, entrypointData: Data) throws {
        if try listApps().contains(where: { $0.id == appID }) { return }
        let candidate = try makeCandidate(appID: appID)
        guard var manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any] else {
            throw StoreError.invalidManifest("seed manifest")
        }
        manifest["id"] = appID
        manifest["version"] = candidate.versionID
        manifest["entrypoint"] = "index.html"
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            .write(to: candidate.directoryURL.appendingPathComponent("appgarden.json"))
        try entrypointData.write(to: candidate.directoryURL.appendingPathComponent("index.html"))
        _ = try promote(candidate)
    }

    private func validate(_ candidate: AppCandidate) throws -> ManifestProjection {
        try validateIdentifier(candidate.appID)
        guard candidate.versionID == candidate.candidateID else {
            throw StoreError.invalidManifest("candidate/version識別子が一致しません")
        }
        let candidateRoot = candidate.directoryURL.standardizedFileURL
        let manifestURL = candidateRoot.appendingPathComponent("appgarden.json")
        guard fileManager.fileExists(atPath: manifestURL.path) else { throw StoreError.missingManifest }
        let projection = try readManifest(at: manifestURL)
        guard projection.id == candidate.appID else { throw StoreError.invalidManifest("idが候補と一致しません") }
        guard projection.version == candidate.versionID else { throw StoreError.invalidManifest("versionが候補と一致しません") }
        guard projection.entrypoint == "index.html" else { throw StoreError.invalidEntrypoint("index.htmlのみ対応しています") }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: candidateRoot,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { throw StoreError.unsafeArtifact("候補を列挙できません") }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { throw StoreError.unsafeArtifact("symlinkは禁止です: \(url.lastPathComponent)") }
            let standardized = url.standardizedFileURL.path
            guard standardized.hasPrefix(candidateRoot.path + "/") else { throw StoreError.unsafeArtifact("path escape") }
            if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
            if total > maximumArtifactBytes { throw StoreError.artifactTooLarge(total) }
        }
        let names = try fileManager.contentsOfDirectory(atPath: candidateRoot.path).sorted()
        guard names == ["appgarden.json", "index.html"] else {
            throw StoreError.unsafeArtifact("候補は appgarden.json と index.html の2ファイルだけにしてください")
        }
        let entrypoint = candidateRoot.appendingPathComponent(projection.entrypoint).standardizedFileURL
        guard entrypoint.path.hasPrefix(candidateRoot.path + "/"), fileManager.fileExists(atPath: entrypoint.path) else {
            throw StoreError.invalidEntrypoint(projection.entrypoint)
        }
        let html = try String(contentsOf: entrypoint, encoding: .utf8).lowercased()
        for forbidden in ["http://", "https://", "src=\"//", "href=\"//", "src='//", "href='//"] where html.contains(forbidden) {
            throw StoreError.unsafeArtifact("外部network参照は禁止です")
        }
        return projection
    }

    private func readManifest(at url: URL) throws -> ManifestProjection {
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw StoreError.invalidManifest("JSON objectではありません")
        }
        func required(_ key: String) throws -> String {
            guard let value = object[key] as? String, !value.isEmpty else { throw StoreError.invalidManifest("\(key)がありません") }
            return value
        }
        return try ManifestProjection(
            id: required("id"), name: required("name"), icon: required("icon"),
            entrypoint: required("entrypoint"), version: required("version")
        )
    }

    private func storedApp(projection: ManifestProjection, appRoot: URL, versionID: String) -> StoredApp {
        let version = appRoot.appendingPathComponent("versions/\(versionID)", isDirectory: true)
        return StoredApp(
            id: projection.id,
            name: projection.name,
            icon: projection.icon,
            versionID: versionID,
            entrypointURL: version.appendingPathComponent(projection.entrypoint),
            dataDirectoryURL: appRoot.appendingPathComponent("data", isDirectory: true)
        )
    }

    private func validateIdentifier(_ value: String) throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !value.isEmpty, value.unicodeScalars.allSatisfy(allowed.contains) else {
            throw StoreError.invalidIdentifier(value)
        }
    }
}
