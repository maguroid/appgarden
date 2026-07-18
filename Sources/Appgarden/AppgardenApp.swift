import AppKit
import AppgardenCore
import SwiftUI

@main
struct AppgardenApp: App {
    @NSApplicationDelegateAdaptor(AppgardenAppDelegate.self) private var appDelegate
    @StateObject private var model = AppgardenModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 640)
                .task { await model.connectIfNeeded() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.applicationDidBecomeActive()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
    }
}

final class AppgardenAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async {
            let application = NSApplication.shared
            let windows = application.windows
            for window in windows {
                window.makeKeyAndOrderFront(nil)
            }
            application.activate(ignoringOtherApps: true)
            Self.log("Appgarden launched: activationPolicy=regular windows=\(windows.count)")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private static func log(_ message: String) {
        let line = "[Appgarden] \(message)\n"
        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
    }
}

@MainActor
final class AppgardenModel: ObservableObject {
    @Published var isAppOpen = false
    @Published var isSidebarOpen = true
    @Published var connection = "Codexを探しています…"
    @Published var account = "認証状態を確認中"
    @Published var progress = "待機中"
    @Published var errorMessage: String?
    @Published var prompt = ""
    @Published var agentMessage = ""
    @Published var isReady = false
    @Published var needsLogin = false
    @Published var isLoginInProgress = false
    @Published var isTurnRunning = false

    private var client: AppServerClient?
    private var eventTask: Task<Void, Never>?
    private var loginPollingTask: Task<Void, Never>?
    private var selectedCodexURL: URL?
    private var threadID: String?
    private var turnID: String?
    private var currentLoginID: String?
    private var hasAttemptedConnection = false

    deinit {
        eventTask?.cancel()
        loginPollingTask?.cancel()
    }

    func connectIfNeeded() async {
        guard !hasAttemptedConnection else { return }
        hasAttemptedConnection = true
        await connect()
    }

    func connect() async {
        eventTask?.cancel()
        if let oldClient = client { await oldClient.stop() }

        let newClient = AppServerClient(configuration: .init(selectedCodexURL: selectedCodexURL))
        client = newClient
        eventTask = Task { [weak self] in
            for await event in newClient.events {
                guard !Task.isCancelled else { break }
                self?.apply(event)
            }
        }

        errorMessage = nil
        isReady = false
        do {
            _ = try await newClient.start()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func chooseCodex() {
        let panel = NSOpenPanel()
        panel.title = "固定版 Codex CLI を選択"
        panel.message = "必要な版: \(ProtocolContract.codexVersion)"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "選択"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectedCodexURL = url
        hasAttemptedConnection = true
        Task { await connect() }
    }

    func openTravelApp() { isAppOpen = true }
    func closeTravelApp() { isAppOpen = false }

    func login() {
        guard let client, isReady, needsLogin, !isLoginInProgress else { return }
        isLoginInProgress = true
        errorMessage = nil
        account = "ブラウザでログインしてください"
        Task {
            do {
                let url = try await client.startChatGPTLogin()
                NSWorkspace.shared.open(url)
                startLoginPolling()
            } catch {
                isLoginInProgress = false
                errorMessage = error.localizedDescription
            }
        }
    }

    func applicationDidBecomeActive() {
        guard isReady else { return }
        Task { await refreshAccount() }
    }

    private func refreshAccount(refreshToken: Bool = false) async {
        guard let client, isReady else { return }
        do {
            _ = try await client.readAccount(refreshToken: refreshToken)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startLoginPolling() {
        loginPollingTask?.cancel()
        loginPollingTask = Task { [weak self] in
            // OAuth completion normally arrives as a notification. Polling is a bounded
            // fallback for missed notifications and browser/app activation races.
            for _ in 0..<15 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.needsLogin else { return }
                await self.refreshAccount()
            }
            guard let self, self.needsLogin else { return }
            self.isLoginInProgress = false
            self.account = "ログイン状態を確認できません。もう一度お試しください。"
        }
    }

    func sendPrompt() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let client, isReady, !needsLogin, !isTurnRunning else { return }
        prompt = ""
        errorMessage = nil
        agentMessage = ""
        isTurnRunning = true
        progress = "エージェントを開始中…"

        Task {
            do {
                let cwd = try Self.candidateWorkspaceURL()
                let activeThreadID = try await client.startOrResumeThread(
                    storedThreadID: threadID,
                    cwd: cwd
                )
                threadID = activeThreadID
                turnID = try await client.startTurn(
                    threadID: activeThreadID,
                    prompt: text,
                    cwd: cwd
                )
            } catch {
                isTurnRunning = false
                progress = "失敗"
                errorMessage = error.localizedDescription
            }
        }
    }

    func interrupt() {
        guard let client, let threadID, let turnID else { return }
        Task {
            do {
                try await client.interrupt(threadID: threadID, turnID: turnID)
                progress = "停止を要求しました"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func apply(_ event: AppServerClient.Event) {
        switch event {
        case .connection(.stopped):
            connection = "未接続"
            isReady = false
        case .connection(.locatingBinary): connection = "Codexを探しています…"
        case .connection(.starting): connection = "App Serverを起動中…"
        case .connection(.initializing): connection = "App Serverと接続中…"
        case .connection(.ready):
            connection = "Codex App Server 接続済み"
            isReady = true
        case .connection(.failed(let message)):
            connection = "接続エラー"
            isReady = false
            errorMessage = message
        case .account(let state):
            // requiresOpenaiAuth describes the provider requirement, not current login state.
            // A supported non-null account is the source of truth for authentication.
            needsLogin = state.requiresOpenaiAuth && !state.isAuthenticated
            if state.isAuthenticated {
                account = state.accountType == "chatgpt" ? "ChatGPT認証済み" : "OpenAI認証済み"
                isLoginInProgress = false
                currentLoginID = nil
                loginPollingTask?.cancel()
            } else if state.requiresOpenaiAuth {
                account = "OpenAIへのログインが必要です"
            } else {
                account = "OpenAI認証は不要です"
            }
        case .loginStarted(let id):
            currentLoginID = id
            account = "ブラウザでログイン中…"
        case .loginCompleted(let id, let success, let error):
            let matchesCurrentAttempt = id == nil || currentLoginID == nil || id == currentLoginID
            if success {
                account = "認証状態を更新中…"
                // Even a completion from an older attempt can have changed the shared account.
                // Always re-read; only clear the current attempt when IDs agree.
                if matchesCurrentAttempt { currentLoginID = nil }
                Task { await refreshAccount(refreshToken: false) }
            } else if matchesCurrentAttempt {
                isLoginInProgress = false
                account = "ログインに失敗しました"
                errorMessage = error ?? "OpenAIログインを完了できませんでした。"
            }
        case .accountUpdated:
            Task { await refreshAccount(refreshToken: false) }
        case .threadStarted(let id): threadID = id
        case .turnStarted(let id):
            turnID = id
            isTurnRunning = true
            progress = "作業中…"
        case .agentMessageDelta(let delta): agentMessage += delta
        case .itemStarted(let type): progress = "\(Self.displayName(for: type))を処理中…"
        case .itemCompleted(let type): progress = "\(Self.displayName(for: type))が完了"
        case .turnCompleted(_, let status, let error):
            isTurnRunning = false
            progress = status == "completed" ? "完了" : status
            errorMessage = error
        case .unsupportedServerRequest(let method):
            errorMessage = "未対応のApp Server要求を拒否しました: \(method)"
        case .log:
            break
        }
    }

    private static func candidateWorkspaceURL() throws -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Appgarden/Workspaces/travel-packing/candidate", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func displayName(for itemType: String) -> String {
        switch itemType {
        case "commandExecution": "コマンド"
        case "fileChange": "ファイル変更"
        case "agentMessage": "回答"
        default: itemType
        }
    }
}

private struct RootView: View {
    @EnvironmentObject private var model: AppgardenModel

    var body: some View {
        ZStack {
            if model.isAppOpen { TravelWorkspaceView() } else { HomeView() }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct HomeView: View {
    @EnvironmentObject private var model: AppgardenModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Appgarden").font(.title2.bold())
                    Text("AIと一緒に、小さなアプリを育てる場所")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                ConnectionBadge()
                Button("Codexを選択…") { model.chooseCodex() }
            }
            .padding(28)

            Spacer()

            Button(action: model.openTravelApp) {
                VStack(spacing: 18) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 28)
                            .fill(.blue.gradient)
                            .frame(width: 128, height: 128)
                        Image(systemName: "suitcase.rolling.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(.white)
                    }
                    Text("旅のパッキング").font(.title3.bold())
                    Text("旅行の持ち物を、バッグごとに整理")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(30)
            }
            .buttonStyle(.plain)

            Spacer()

            if model.needsLogin {
                VStack(spacing: 8) {
                    Text(model.account).font(.callout).foregroundStyle(.secondary)
                    Button(model.isLoginInProgress ? "ブラウザでログイン中…" : "OpenAIにログイン", action: model.login)
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isLoginInProgress)
                }
                .padding(.bottom, 14)
            }

            PromptBar()
                .padding(28)
        }
    }
}

private struct TravelWorkspaceView: View {
    @EnvironmentObject private var model: AppgardenModel

    var body: some View {
        ZStack(alignment: .trailing) {
            PackingWebView()
                .ignoresSafeArea()

            VStack {
                HStack {
                    Button(action: model.closeTravelApp) {
                        Image(systemName: "house.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                    Button {
                        withAnimation(.snappy) { model.isSidebarOpen.toggle() }
                    } label: {
                        Image(systemName: model.isSidebarOpen ? "sidebar.right" : "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
            }
            .padding(18)

            if model.isSidebarOpen {
                SidebarView()
                    .frame(width: 360)
                    .background(.ultraThickMaterial)
                    .shadow(color: .black.opacity(0.18), radius: 24, x: -8)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }
}

private struct SidebarView: View {
    @EnvironmentObject private var model: AppgardenModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(.blue)
                Text("Appgarden Agent").font(.headline)
                Spacer()
                ConnectionBadge()
            }
            Divider()
            Text(model.progress).font(.subheadline.bold())
            if !model.agentMessage.isEmpty {
                ScrollView {
                    Text(model.agentMessage)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            } else {
                Text("追加したい機能や、直したいところを伝えてください。")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            if let error = model.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(10)
                    .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            if model.needsLogin {
                Button(model.isLoginInProgress ? "ブラウザでログイン中…" : "OpenAIにログイン", action: model.login)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isLoginInProgress)
            }
            PromptBar()
            if model.isTurnRunning {
                Button("作業を停止", role: .destructive, action: model.interrupt)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(20)
    }
}

private struct PromptBar: View {
    @EnvironmentObject private var model: AppgardenModel

    var body: some View {
        HStack(spacing: 10) {
            TextField("例: チェック済みを下にまとめて", text: $model.prompt, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .onSubmit(model.sendPrompt)
            Button(action: model.sendPrompt) {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.plain)
            .disabled(!model.isReady || model.needsLogin || model.isTurnRunning || model.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary))
    }
}

private struct ConnectionBadge: View {
    @EnvironmentObject private var model: AppgardenModel

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(model.isReady ? .green : .orange).frame(width: 8, height: 8)
            Text(model.connection).lineLimit(1)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .help(model.account)
    }
}
