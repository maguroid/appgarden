@testable import AppgardenCore
import Foundation
import Testing

struct ProtocolContractTests {
    private let fixtureDirectory = "codex-0.145.0-alpha.18"

    @Test func fixedVersionAndStableMethodsMatchSnapshot() throws {
        let snapshot: ContractSnapshot = try decodeFixture("contract.schema", extension: "json")
        #expect(snapshot.codexVersion == ProtocolContract.codexVersion)
        #expect(snapshot.experimentalApi == false)
        #expect(Set(snapshot.requests.keys) == Set(ProtocolContract.supportedMethods))
        #expect(snapshot.requests["turn/start"] == ["threadId", "input"])
        #expect(snapshot.requests["turn/interrupt"] == ["threadId", "turnId"])
    }

    @Test func initializeRequestUsesNarrowStableShape() throws {
        let params = InitializeParams(
            clientInfo: .init(name: ProtocolContract.clientName, version: ProtocolContract.clientVersion, title: "Appgarden"),
            capabilities: .init(experimentalApi: false)
        )
        let value = try JSONValue.encode(params)
        #expect(value["clientInfo"]?["name"]?.stringValue == "appgarden")
        #expect(value["capabilities"]?["experimentalApi"] == .bool(false))
    }

    @Test func responseFixturesDecodeThroughThePinnedEnvelope() throws {
        let initializeEnvelope: RPCEnvelope = try decodeFixture("initialize-response", extension: "json")
        let initialize = try #require(initializeEnvelope.result).decode(InitializeResponse.self)
        #expect(initialize.platformOs == "macos")

        let accountEnvelope: RPCEnvelope = try decodeFixture("account-response", extension: "json")
        let account = try #require(accountEnvelope.result).decode(AccountState.self)
        #expect(account.requiresOpenaiAuth)
        #expect(!account.isAuthenticated)

        let authenticatedEnvelope: RPCEnvelope = try decodeFixture("account-authenticated-response", extension: "json")
        let authenticated = try #require(authenticatedEnvelope.result).decode(AccountState.self)
        #expect(authenticated.requiresOpenaiAuth)
        #expect(authenticated.accountType == "chatgpt")
        #expect(authenticated.isAuthenticated)

        let threadEnvelope: RPCEnvelope = try decodeFixture("thread-start-response", extension: "json")
        let thread = try #require(threadEnvelope.result).decode(ThreadResponse.self)
        #expect(thread.thread.id == "thread_fixture")

        let turnEnvelope: RPCEnvelope = try decodeFixture("turn-start-response", extension: "json")
        let turn = try #require(turnEnvelope.result).decode(TurnResponse.self)
        #expect(turn.turn.id == "turn_fixture")
    }

    @Test func notificationFixturesDecodeThroughThePinnedEnvelope() throws {
        let deltaEnvelope: RPCEnvelope = try decodeFixture("agent-message-delta", extension: "json")
        #expect(deltaEnvelope.method == "item/agentMessage/delta")
        let delta = try #require(deltaEnvelope.params).decode(AgentMessageDeltaParams.self)
        #expect(delta.delta == "こんにちは")

        let completedEnvelope: RPCEnvelope = try decodeFixture("turn-completed", extension: "json")
        #expect(completedEnvelope.method == "turn/completed")
        let completed = try #require(completedEnvelope.params).decode(TurnNotificationParams.self)
        #expect(completed.turn.status == "completed")
        #expect(completed.turn.error == nil)

        let loginEnvelope: RPCEnvelope = try decodeFixture("account-login-completed", extension: "json")
        #expect(loginEnvelope.method == "account/login/completed")
        let login = try #require(loginEnvelope.params).decode(AccountLoginCompletedParams.self)
        #expect(login.loginId == "login_fixture")
        #expect(login.success)
        #expect(login.error == nil)

        let accountUpdatedEnvelope: RPCEnvelope = try decodeFixture("account-updated", extension: "json")
        #expect(accountUpdatedEnvelope.method == "account/updated")
        let accountUpdated = try #require(accountUpdatedEnvelope.params).decode(AccountUpdatedParams.self)
        #expect(accountUpdated.authMode == "chatgpt")
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["APPGARDEN_RUN_CODEX_SMOKE"] == "1",
        "Set APPGARDEN_RUN_CODEX_SMOKE=1 to exercise the pinned local Codex process."
    ))
    func localAppServerHandshakeWhenEnabled() async throws {
        let binaryPath = ProcessInfo.processInfo.environment["APPGARDEN_CODEX_PATH"]
            ?? "/Applications/ChatGPT.app/Contents/Resources/codex"
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            Issue.record("Pinned local Codex is not installed at \(binaryPath)")
            return
        }
        let codexHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppgardenCodexSmoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: codexHome) }

        let client = AppServerClient(configuration: .init(
            selectedCodexURL: URL(fileURLWithPath: binaryPath),
            codexHomeURL: codexHome
        ))
        _ = try await client.start()
        await client.stop()
    }

    private func decodeFixture<T: Decodable>(_ name: String, extension fileExtension: String) throws -> T {
        let url = try #require(Bundle.module.url(
            forResource: name,
            withExtension: fileExtension,
            subdirectory: fixtureDirectory
        ))
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }
}

private struct ContractSnapshot: Decodable {
    let codexVersion: String
    let experimentalApi: Bool
    let requests: [String: [String]]
    let notifications: [String: [String]]
}
