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
                .frame(minWidth: 320, minHeight: 480)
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
    @Published var apps: [StoredApp] = []
    @Published var currentApp: StoredApp?
    @Published var toastMessage: String?
    @Published var newAppID: String?
    @Published var generationFailed = false
    @Published var isSidebarOpen = false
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
    private let artifactStore = AppArtifactStore()
    private var activeCandidate: AppCandidate?
    private var threadIDs: [String: String] = [:]
    private var lastPrompt = ""

    deinit {
        eventTask?.cancel()
        loginPollingTask?.cancel()
    }

    func connectIfNeeded() async {
        guard !hasAttemptedConnection else { return }
        hasAttemptedConnection = true
        await bootstrapCatalog()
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
        panel.title = "Codex CLI を選択"
        panel.message = "動作確認版: \(ProtocolContract.codexVersion)"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "選択"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectedCodexURL = url
        hasAttemptedConnection = true
        Task { await connect() }
    }

    func openApp(_ app: StoredApp) {
        currentApp = app
        isAppOpen = true
        isSidebarOpen = false
    }

    func closeTravelApp() {
        currentApp = nil
        isAppOpen = false
    }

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
        lastPrompt = text
        errorMessage = nil
        generationFailed = false
        agentMessage = ""
        isTurnRunning = true
        isSidebarOpen = true
        progress = "エージェントを開始中…"

        Task {
            do {
                let appID = currentApp?.id ?? "app-\(UUID().uuidString.lowercased())"
                let candidate = try await artifactStore.makeCandidate(appID: appID, copying: currentApp)
                activeCandidate = candidate
                let cwd = candidate.directoryURL
                let instruction = Self.artifactPrompt(
                    userPrompt: text,
                    appID: appID,
                    versionID: candidate.versionID,
                    isUpdate: currentApp != nil
                )
                let activeThreadID = try await client.startOrResumeThread(
                    storedThreadID: threadIDs[appID],
                    cwd: cwd
                )
                threadID = activeThreadID
                threadIDs[appID] = activeThreadID
                turnID = try await client.startTurn(
                    threadID: activeThreadID,
                    prompt: instruction,
                    cwd: cwd
                )
            } catch {
                if let candidate = activeCandidate { await artifactStore.discard(candidate) }
                activeCandidate = nil
                isTurnRunning = false
                progress = "失敗"
                errorMessage = error.localizedDescription
                generationFailed = true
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
            Self.logDiagnostic("turn started id=\(id)")
        case .agentMessageDelta(let delta): agentMessage += delta
        case .itemStarted(let type): progress = "\(Self.displayName(for: type))を処理中…"
        case .itemCompleted(let type):
            if type == "agentMessage" {
                progress = "回答を受け取りました。生成の完了を待っています…"
            } else {
                progress = "\(Self.displayName(for: type))が完了"
            }
        case .turnCompleted(_, let status, let error):
            isTurnRunning = false
            Self.logDiagnostic("turn completed status=\(status) error=\(error ?? "none") candidate=\(activeCandidate?.candidateID ?? "none")")
            if status == "completed", error == nil, let candidate = activeCandidate {
                progress = "生成物を検証中…"
                Task { await finishCandidate(candidate) }
            } else {
                let failedCandidate = activeCandidate
                activeCandidate = nil
                progress = "生成に失敗しました"
                errorMessage = error ?? "Codexのturnが \(status) で終了しました。"
                generationFailed = true
                if let failedCandidate { Task { await artifactStore.discard(failedCandidate) } }
            }
        case .unsupportedServerRequest(let method):
            errorMessage = "未対応のApp Server要求を拒否しました: \(method)"
        case .log:
            break
        }
    }

    func retryGeneration() {
        guard !lastPrompt.isEmpty else { return }
        prompt = lastPrompt
        sendPrompt()
    }

    func returnHomeAfterFailure() {
        generationFailed = false
        errorMessage = nil
        closeTravelApp()
    }

    private func finishCandidate(_ candidate: AppCandidate) async {
        do {
            let app = try await artifactStore.promote(candidate)
            Self.logDiagnostic("artifact promoted app=\(app.id) version=\(app.versionID)")
            apps = try await artifactStore.listApps()
            Self.logDiagnostic("catalog reloaded count=\(apps.count)")
            activeCandidate = nil
            progress = "完了"
            generationFailed = false
            currentApp = nil
            isAppOpen = false
            isSidebarOpen = false
            toastMessage = "\(app.name)をホームに追加しました"
            newAppID = app.id
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.toastMessage = nil
                self?.newAppID = nil
            }
        } catch {
            await artifactStore.discard(candidate)
            Self.logDiagnostic("artifact promotion failed candidate=\(candidate.candidateID) error=\(error.localizedDescription)")
            activeCandidate = nil
            progress = "生成物を格納できませんでした"
            errorMessage = error.localizedDescription
            generationFailed = true
        }
    }

    private func bootstrapCatalog() async {
        do {
            if let htmlURL = Bundle.module.url(forResource: "travel-packing", withExtension: "html") {
                let manifest: [String: Any] = [
                    "id": "travel-packing", "name": "旅のパッキング",
                    "icon": "🧳", "entrypoint": "index.html", "version": "seed"
                ]
                try await artifactStore.ensureSeedApp(
                    appID: "travel-packing",
                    manifestData: JSONSerialization.data(withJSONObject: manifest),
                    entrypointData: Data(contentsOf: htmlURL)
                )
            }
            apps = try await artifactStore.listApps()
        } catch {
            errorMessage = "アプリ一覧を読み込めません: \(error.localizedDescription)"
        }
    }

    private static func artifactPrompt(userPrompt: String, appID: String, versionID: String, isUpdate: Bool) -> String {
        """
        You are generating an Appgarden local web app. Work only in the current working directory.
        \(isUpdate ? "Modify the existing candidate files." : "Create a new app from an empty candidate directory.")
        Produce exactly two files and no others:
        1. index.html — a complete, usable, self-contained local app. Inline all CSS and JavaScript. Do not use network URLs, CDNs, remote fonts, or external resources.
        2. appgarden.json — valid JSON with at least these exact fields:
           {"id":"\(appID)","name":"short Japanese app name","icon":"one emoji","entrypoint":"index.html","version":"\(versionID)"}
        Do not return the artifact only in your message; you must write both files to the working directory.
        Preserve any unknown fields already present in appgarden.json when updating.

        User request:
        \(userPrompt)
        """
    }

    private static func displayName(for itemType: String) -> String {
        switch itemType {
        case "commandExecution": "コマンド"
        case "fileChange": "ファイル変更"
        case "agentMessage": "回答"
        default: itemType
        }
    }

    private static func logDiagnostic(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data("[Appgarden] \(message)\n".utf8))
    }
}

private struct RootView: View {
    @EnvironmentObject private var model: AppgardenModel

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .trailing) {
                if model.generationFailed {
                    GenerationFailureView()
                } else if model.isAppOpen, let app = model.currentApp {
                    TravelWorkspaceView(app: app)
                } else if model.isAppOpen {
                    MissingCurrentAppView()
                } else {
                    HomeView()
                }

                if !model.generationFailed, !model.isAppOpen, model.isSidebarOpen {
                    SidebarView()
                        .frame(width: min(360, max(0, proxy.size.width - 24)))
                        .background(.ultraThickMaterial)
                        .shadow(color: .black.opacity(0.18), radius: 24, x: -8)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                if let toast = model.toastMessage {
                    VStack {
                        HStack {
                            Spacer()
                            Text(toast)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(.regularMaterial, in: Capsule())
                                .shadow(radius: 12)
                        }
                        Spacer()
                    }
                    .padding(20)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: model.isSidebarOpen)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct MissingCurrentAppView: View {
    @EnvironmentObject private var model: AppgardenModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "questionmark.app.dashed").font(.system(size: 42))
            Text("このアプリを開けません").font(.title2.bold())
            Text("現在版が見つからないか、ファイルが壊れています。")
                .foregroundStyle(.secondary)
            Button("ホームに戻る", action: model.closeTravelApp)
                .buttonStyle(.borderedProminent)
        }
        .padding(32)
    }
}

private struct HomeView: View {
    @EnvironmentObject private var model: AppgardenModel
    @AccessibilityFocusState private var focusedAppID: String?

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

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 24)], spacing: 28) {
                    ForEach(model.apps) { app in
                        Button { model.openApp(app) } label: {
                            VStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 24)
                                        .fill(.blue.gradient)
                                        .frame(width: 112, height: 112)
                                    Text(app.icon).font(.system(size: 48))
                                }
                                Text(app.name).font(.headline).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .padding(8)
                        .background(
                            model.newAppID == app.id ? Color.accentColor.opacity(0.16) : .clear,
                            in: RoundedRectangle(cornerRadius: 20)
                        )
                        .accessibilityFocused($focusedAppID, equals: app.id)
                    }
                }
                .padding(28)
            }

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
        .onChange(of: model.newAppID) { _, value in
            focusedAppID = value
        }
    }
}

private struct TravelWorkspaceView: View {
    @EnvironmentObject private var model: AppgardenModel
    let app: StoredApp

    var body: some View {
        GeometryReader { proxy in
            let sidebarWidth = min(360, max(0, proxy.size.width - 24))
            ZStack(alignment: .trailing) {
                PackingWebView(pageURL: app.entrypointURL)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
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
                        .frame(width: sidebarWidth)
                        .background(.ultraThickMaterial)
                        .shadow(color: .black.opacity(0.18), radius: 24, x: -8)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
    }
}

private struct GenerationFailureView: View {
    @EnvironmentObject private var model: AppgardenModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44)).foregroundStyle(.orange)
            Text("アプリを格納できませんでした").font(.title2.bold())
            Text(model.errorMessage ?? "生成物を確認できませんでした。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            HStack {
                Button("ホームに戻る", action: model.returnHomeAfterFailure)
                Button("再試行", action: model.retryGeneration)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(32)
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
