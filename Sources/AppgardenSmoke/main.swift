import AppgardenCore
import Foundation

@main
struct AppgardenSmoke {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        let binaryPath = environment["APPGARDEN_CODEX_PATH"]
            ?? "/Applications/ChatGPT.app/Contents/Resources/codex"
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppgardenCodexSmoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let client = AppServerClient(configuration: .init(
            selectedCodexURL: URL(fileURLWithPath: binaryPath),
            codexHomeURL: home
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
}
