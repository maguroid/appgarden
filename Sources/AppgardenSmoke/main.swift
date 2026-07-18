import AppgardenCore
import Foundation

@main
struct AppgardenSmoke {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        if environment["APPGARDEN_ARTIFACT_SMOKE"] == "1" {
            try await runArtifactSmoke()
        }
        let binaryPath = environment["APPGARDEN_CODEX_PATH"]
            ?? "/Applications/ChatGPT.app/Contents/Resources/codex"
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppgardenCodexSmoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let client = AppServerClient(configuration: .init(
            selectedCodexURL: URL(fileURLWithPath: binaryPath),
            codexHomeURL: home,
            testedVersion: environment["APPGARDEN_SMOKE_REFERENCE_VERSION"] ?? ProtocolContract.codexVersion
        ))
        let account = try await client.start()
        print("handshake=ok version=\(ProtocolContract.codexVersion) requiresOpenaiAuth=\(account.requiresOpenaiAuth)")
        if account.requiresOpenaiAuth, environment["APPGARDEN_SMOKE_LOGIN"] == "1" {
            let authURL = try await client.startChatGPTLogin()
            print("loginStart=ok scheme=\(authURL.scheme ?? "unknown") host=\(authURL.host ?? "unknown")")
            let redirectValue = URLComponents(url: authURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "redirect_uri" })?.value
            if let redirectValue, let callback = URL(string: redirectValue) {
                print("loginCallback scheme=\(callback.scheme ?? "unknown") host=\(callback.host ?? "unknown") port=\(callback.port.map(String.init) ?? "default") path=\(callback.path)")
            } else {
                print("loginCallback=missing")
            }
        }
        await client.stop()
    }

    private static func runArtifactSmoke() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppgardenArtifactSmoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AppArtifactStore(rootURL: root)
        let candidate = try await store.makeCandidate(appID: "smoke-app")
        let manifest: [String: Any] = [
            "id": "smoke-app", "name": "Smoke App", "icon": "🧪",
            "entrypoint": "index.html", "version": candidate.versionID,
            "unknownFutureField": ["preserved": true],
        ]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: candidate.directoryURL.appendingPathComponent("appgarden.json"))
        try Data("<!doctype html><meta name=viewport content='width=device-width'><h1>Smoke</h1>".utf8)
            .write(to: candidate.directoryURL.appendingPathComponent("index.html"))
        let promoted = try await store.promote(candidate)
        let catalog = try await store.listApps()
        guard promoted.id == "smoke-app", catalog.count == 1,
              catalog.first?.id == promoted.id,
              catalog.first?.versionID == promoted.versionID else {
            throw AppArtifactStore.StoreError.invalidManifest("catalog reload count=\(catalog.count) ids=\(catalog.map(\.id))")
        }
        let preserved = try JSONSerialization.jsonObject(
            with: Data(contentsOf: promoted.entrypointURL.deletingLastPathComponent().appendingPathComponent("appgarden.json"))
        ) as? [String: Any]
        guard preserved?["unknownFutureField"] != nil else {
            throw AppArtifactStore.StoreError.invalidManifest("unknown field preservation")
        }
        try FileManager.default.removeItem(at: promoted.entrypointURL)
        guard try await store.listApps().isEmpty else {
            throw AppArtifactStore.StoreError.invalidManifest("broken catalog entry was not skipped")
        }
        print("artifactLoop=ok app=\(promoted.id) version=\(promoted.versionID) catalog=\(catalog.count)")
    }
}
