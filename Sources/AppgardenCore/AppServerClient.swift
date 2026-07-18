import Foundation

public actor AppServerClient {
    public struct Configuration: Sendable {
        public var selectedCodexURL: URL?
        public var codexHomeURL: URL
        public var testedVersion: String

        public init(
            selectedCodexURL: URL? = nil,
            codexHomeURL: URL = AppServerClient.defaultCodexHomeURL(),
            testedVersion: String = ProtocolContract.codexVersion
        ) {
            self.selectedCodexURL = selectedCodexURL
            self.codexHomeURL = codexHomeURL
            self.testedVersion = testedVersion
        }
    }

    public enum ConnectionState: Sendable, Equatable {
        case stopped
        case locatingBinary
        case starting
        case initializing
        case ready
        case failed(String)
    }

    public enum Event: Sendable, Equatable {
        case connection(ConnectionState)
        case account(AccountState)
        case loginStarted(id: String)
        case loginCompleted(id: String?, success: Bool, error: String?)
        case accountUpdated(authMode: String?)
        case threadStarted(String)
        case turnStarted(String)
        case agentMessageDelta(String)
        case itemStarted(type: String)
        case itemCompleted(type: String)
        case turnCompleted(id: String, status: String, error: String?)
        case unsupportedServerRequest(method: String)
        case log(String)
    }

    public enum ClientError: LocalizedError, Sendable, Equatable {
        case codexNotFound
        case processNotRunning
        case malformedMessage(String)
        case requiredMethodUnavailable(String)
        case incompatibleResponse(method: String, detail: String)
        case rpc(code: Int, message: String)
        case terminated(Int32)

        public var errorDescription: String? {
            switch self {
            case .codexNotFound: "対応するCodexが見つかりません。"
            case .processNotRunning: "Codex App Serverへ接続していません。"
            case .malformedMessage(let detail): "App Serverの応答を解釈できません: \(detail)"
            case .requiredMethodUnavailable(let method): "このCodexでは必要なApp Server機能を利用できません: \(method)"
            case .incompatibleResponse(let method, let detail): "このCodexのApp Server応答は互換性がありません（\(method)）: \(detail)"
            case .rpc(let code, let message): "App Serverエラー \(code): \(message)"
            case .terminated(let status): "Codex App Serverが終了しました（status \(status)）。"
            }
        }
    }

    public nonisolated let events: AsyncStream<Event>
    private let eventContinuation: AsyncStream<Event>.Continuation
    private var configuration: Configuration
    private var process: Process?
    private var inputHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var nextRequestID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var stopping = false

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        let pair = AsyncStream<Event>.makeStream()
        self.events = pair.stream
        self.eventContinuation = pair.continuation
    }

    public static func defaultCodexHomeURL(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Appgarden/CodexHome", isDirectory: true)
    }

    public func start() async throws -> AccountState {
        guard process == nil else { throw ClientError.processNotRunning }
        stopping = false
        emit(.connection(.locatingBinary))
        do {
            let binary = try resolveCodexBinary()
            let actualVersion = try Self.runAndCapture(binary: binary, arguments: ["--version"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if actualVersion != configuration.testedVersion {
                emit(.log("Codex version differs from tested reference \(configuration.testedVersion): \(actualVersion)"))
            }
            try FileManager.default.createDirectory(
                at: configuration.codexHomeURL,
                withIntermediateDirectories: true
            )
            emit(.connection(.starting))
            try launch(binary: binary)
            emit(.connection(.initializing))

            let initialize = InitializeParams(
                clientInfo: .init(
                    name: ProtocolContract.clientName,
                    version: ProtocolContract.clientVersion,
                    title: "Appgarden"
                ),
                capabilities: .init(experimentalApi: false)
            )
            let _: InitializeResponse = try await request(method: "initialize", params: initialize)
            try sendNotification(RPCNotification(method: "initialized"))
            let account: AccountState = try await request(
                method: "account/read",
                params: ["refreshToken": false]
            )
            emit(.account(account))
            emit(.connection(.ready))
            return account
        } catch {
            emit(.connection(.failed(error.localizedDescription)))
            await stop()
            throw error
        }
    }

    public func startOrResumeThread(storedThreadID: String?, cwd: URL) async throws -> String {
        let response: ThreadResponse
        if let storedThreadID {
            response = try await request(
                method: "thread/resume",
                params: ThreadResumeParams(threadId: storedThreadID)
            )
        } else {
            response = try await request(
                method: "thread/start",
                params: ThreadParams(cwd: cwd.path, sandbox: "workspace-write")
            )
        }
        emit(.threadStarted(response.thread.id))
        return response.thread.id
    }

    public func startChatGPTLogin() async throws -> URL {
        let response: ChatGPTLoginResponse = try await request(
            method: "account/login/start",
            params: ChatGPTLoginParams()
        )
        guard let url = URL(string: response.authUrl) else {
            throw ClientError.malformedMessage("account/login/start returned an invalid authUrl")
        }
        emit(.loginStarted(id: response.loginId))
        return url
    }

    public func readAccount(refreshToken: Bool = false) async throws -> AccountState {
        let account: AccountState = try await request(
            method: "account/read",
            params: ["refreshToken": refreshToken]
        )
        emit(.account(account))
        return account
    }

    public func startTurn(threadID: String, prompt: String, cwd: URL? = nil) async throws -> String {
        let response: TurnResponse = try await request(
            method: "turn/start",
            params: TurnStartParams(
                threadId: threadID,
                input: [TextUserInput(text: prompt)],
                cwd: cwd?.path
            )
        )
        emit(.turnStarted(response.turn.id))
        return response.turn.id
    }

    public func interrupt(threadID: String, turnID: String) async throws {
        let _: JSONValue = try await requestValue(
            method: "turn/interrupt",
            params: TurnInterruptParams(threadId: threadID, turnId: turnID)
        )
    }

    public func stop() async {
        stopping = true
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        stdoutHandle = nil
        stderrHandle = nil
        try? inputHandle?.close()
        inputHandle = nil
        if let process, process.isRunning { process.terminate() }
        self.process = nil
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations { continuation.resume(throwing: ClientError.processNotRunning) }
        emit(.connection(.stopped))
    }

    private func emit(_ event: Event) { eventContinuation.yield(event) }

    private func resolveCodexBinary() throws -> URL {
        var candidates: [URL] = []
        if let selected = configuration.selectedCodexURL { candidates.append(selected) }
        candidates += [
            URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex"),
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/codex"),
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map {
                URL(fileURLWithPath: String($0)).appendingPathComponent("codex")
            }
        }
        guard let result = candidates.first(where: {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }) else { throw ClientError.codexNotFound }
        return result
    }

    private static func runAndCapture(binary: URL, arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = binary
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ClientError.terminated(process.terminationStatus) }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    private func launch(binary: URL) throws {
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = binary
        // stdio:// is the version-pinned default. Keeping the invocation argument-free
        // also matches the public App Server quickstart contract.
        process.arguments = ["app-server"]
        var environment = ProcessInfo.processInfo.environment
        environment["CODEX_HOME"] = configuration.codexHomeURL.path
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        process.terminationHandler = { [weak self] process in
            Task { await self?.processTerminated(status: process.terminationStatus) }
        }
        try process.run()
        self.process = process
        self.inputHandle = stdin.fileHandleForWriting

        let stdoutHandle = stdout.fileHandleForReading
        self.stdoutHandle = stdoutHandle
        stdoutHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { await self?.consumeStdout(data) }
        }
        let stderrHandle = stderr.fileHandleForReading
        self.stderrHandle = stderrHandle
        stderrHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let message = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty { Task { await self?.emit(.log("stderr: \(message)")) } }
        }
    }

    private func request<P: Encodable, R: Decodable>(method: String, params: P) async throws -> R {
        do {
            let value = try await requestValue(method: method, params: params)
            do { return try value.decode(R.self) }
            catch { throw ClientError.incompatibleResponse(method: method, detail: error.localizedDescription) }
        } catch ClientError.rpc(let code, _) where code == -32601 {
            throw ClientError.requiredMethodUnavailable(method)
        }
    }

    private func requestValue<P: Encodable>(method: String, params: P) async throws -> JSONValue {
        guard process?.isRunning == true else { throw ClientError.processNotRunning }
        let id = nextRequestID
        nextRequestID += 1
        let encodedParams = try JSONValue.encode(params)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do { try send(RPCRequest(id: id, method: method, params: encodedParams)) }
            catch {
                pending.removeValue(forKey: id)
                continuation.resume(throwing: error)
            }
        }
    }

    private func send<T: Encodable>(_ message: T) throws {
        guard let inputHandle else { throw ClientError.processNotRunning }
        var data = try JSONEncoder().encode(message)
        data.append(0x0A)
        try inputHandle.write(contentsOf: data)
    }

    private func sendNotification(_ notification: RPCNotification) throws { try send(notification) }

    private func consumeStdout(_ data: Data) {
        stdoutBuffer.append(data)
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer[..<newline]
            stdoutBuffer.removeSubrange(...newline)
            guard !line.isEmpty else { continue }
            do {
                let envelope = try JSONDecoder().decode(RPCEnvelope.self, from: Data(line))
                handle(envelope)
            } catch {
                emit(.log("Ignored malformed JSONL: \(error.localizedDescription)"))
            }
        }
    }

    private func handle(_ envelope: RPCEnvelope) {
        if let method = envelope.method, let id = envelope.id {
            emit(.unsupportedServerRequest(method: method))
            do {
                try send(RPCErrorResponse(
                    id: id,
                    error: RPCErrorBody(code: -32601, message: "Unsupported server request: \(method)")
                ))
            } catch { emit(.log("Failed unsupported response: \(error.localizedDescription)")) }
            return
        }
        if let id = envelope.id?.intValue, let continuation = pending.removeValue(forKey: id) {
            if let error = envelope.error {
                continuation.resume(throwing: ClientError.rpc(code: error.code, message: error.message))
            } else if let result = envelope.result {
                continuation.resume(returning: result)
            } else {
                continuation.resume(throwing: ClientError.malformedMessage("response \(id) has no result"))
            }
            return
        }
        guard let method = envelope.method else { return }
        handleNotification(method: method, params: envelope.params ?? .object([:]))
    }

    private func handleNotification(method: String, params: JSONValue) {
        do {
            switch method {
            case "item/agentMessage/delta":
                emit(.agentMessageDelta(try params.decode(AgentMessageDeltaParams.self).delta))
            case "item/started":
                let value = try params.decode(ItemNotificationParams.self)
                emit(.itemStarted(type: value.item["type"]?.stringValue ?? "unknown"))
            case "item/completed":
                let value = try params.decode(ItemNotificationParams.self)
                emit(.itemCompleted(type: value.item["type"]?.stringValue ?? "unknown"))
            case "turn/started":
                emit(.turnStarted(try params.decode(TurnNotificationParams.self).turn.id))
            case "turn/completed":
                let value = try params.decode(TurnNotificationParams.self)
                emit(.turnCompleted(
                    id: value.turn.id,
                    status: value.turn.status,
                    error: value.turn.error?["message"]?.stringValue
                ))
            case "account/login/completed":
                let value = try params.decode(AccountLoginCompletedParams.self)
                emit(.loginCompleted(id: value.loginId, success: value.success, error: value.error))
            case "account/updated":
                let value = try params.decode(AccountUpdatedParams.self)
                emit(.accountUpdated(authMode: value.authMode))
            default:
                emit(.log("Ignored notification: \(method)"))
            }
        } catch {
            emit(.log("Ignored incompatible \(method): \(error.localizedDescription)"))
        }
    }

    private func processTerminated(status: Int32) {
        process = nil
        inputHandle = nil
        if !stopping {
            let error = ClientError.terminated(status)
            let continuations = pending.values
            pending.removeAll()
            for continuation in continuations { continuation.resume(throwing: error) }
            emit(.connection(.failed(error.localizedDescription)))
        }
    }
}
