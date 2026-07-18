import Foundation

public enum ProtocolContract {
    public static let codexVersion = "codex-cli 0.145.0-alpha.18"
    public static let clientName = "appgarden"
    public static let clientVersion = "0.1.0"
    public static let supportedMethods = [
        "initialize", "account/read", "thread/start", "thread/resume",
        "account/login/start", "turn/start", "turn/interrupt",
    ]
}

struct RPCRequest: Encodable, Sendable {
    let id: Int
    let method: String
    let params: JSONValue
}

struct RPCNotification: Encodable, Sendable {
    let method: String
}

struct RPCErrorBody: Codable, Sendable, Equatable {
    let code: Int
    let message: String
}

struct RPCErrorResponse: Encodable, Sendable {
    let id: JSONValue
    let error: RPCErrorBody
}

struct RPCEnvelope: Decodable, Sendable {
    let id: JSONValue?
    let method: String?
    let params: JSONValue?
    let result: JSONValue?
    let error: RPCErrorBody?
}

struct InitializeParams: Codable, Sendable {
    struct ClientInfo: Codable, Sendable {
        let name: String
        let version: String
        let title: String?
    }
    struct Capabilities: Codable, Sendable {
        let experimentalApi: Bool
    }
    let clientInfo: ClientInfo
    let capabilities: Capabilities
}

struct InitializeResponse: Codable, Sendable {
    let codexHome: String
    let platformFamily: String
    let platformOs: String
    let userAgent: String
}

public struct AccountState: Codable, Sendable, Equatable {
    public let requiresOpenaiAuth: Bool
    public let account: JSONValue?

    public var accountType: String? { account?["type"]?.stringValue }

    public var isAuthenticated: Bool {
        guard let accountType else { return false }
        return ["chatgpt", "apiKey", "amazonBedrock"].contains(accountType)
    }
}

struct ChatGPTLoginParams: Encodable, Sendable {
    let type = "chatgpt"
}

struct ChatGPTLoginResponse: Decodable, Sendable {
    let type: String
    let loginId: String
    let authUrl: String
}

struct AccountLoginCompletedParams: Decodable, Sendable {
    let loginId: String?
    let success: Bool
    let error: String?
}

struct AccountUpdatedParams: Decodable, Sendable {
    let authMode: String?
    let planType: String?
}

struct ThreadParams: Codable, Sendable {
    let cwd: String?
    let sandbox: String?
}

struct ThreadResumeParams: Codable, Sendable {
    let threadId: String
}

struct ThreadResponse: Codable, Sendable {
    struct Thread: Codable, Sendable { let id: String }
    let thread: Thread
}

struct TextUserInput: Codable, Sendable {
    let type: String
    let text: String

    init(text: String) {
        self.type = "text"
        self.text = text
    }
}

struct TurnStartParams: Codable, Sendable {
    let threadId: String
    let input: [TextUserInput]
    let cwd: String?
}

struct TurnResponse: Codable, Sendable {
    struct Turn: Codable, Sendable { let id: String }
    let turn: Turn
}

struct TurnInterruptParams: Codable, Sendable {
    let threadId: String
    let turnId: String
}

struct AgentMessageDeltaParams: Codable, Sendable {
    let threadId: String
    let turnId: String
    let itemId: String
    let delta: String
}

struct ItemNotificationParams: Codable, Sendable {
    let threadId: String
    let turnId: String
    let item: JSONValue
}

struct TurnNotificationParams: Codable, Sendable {
    struct Turn: Codable, Sendable {
        let id: String
        let status: String
        let error: JSONValue?
    }
    let threadId: String
    let turn: Turn
}
