import AppKit

/// What the Settings window shows and does. The coordinator fills the
/// snapshot fields and the action closures (as `StatusMenuController` gets
/// its closures); the model refreshes whenever the window opens and after
/// each action.
@MainActor
final class SettingsModel: ObservableObject {
    enum AgentsStatus: Equatable {
        case checking
        case known(hooks: CLIReports.Check?, skill: CLIReports.Check?)
    }

    // Snapshot from the coordinator.
    @Published var loginState: LoginItem.State = .unavailable
    @Published var petVisible = false
    @Published var terminalEnabled = false
    @Published var notificationSummary = ""
    @Published var notificationsAuthorized = false
    @Published var notifyLongWait = false
    @Published var clickUpConnected = false
    @Published var clickUpStatus: String?
    @Published var updateCheckEnabled = false
    @Published var updateCheckAllowed = true
    @Published var voiceTypingEnabled = false
    @Published var voiceAccessibilityMissing = false
    /// Voice typing is on but another app owns ⌃⌥⌘V (the hands-free chord; the voice key is separate).
    @Published var voiceShortcutTaken = false
    @Published var screenshotHotkeyEnabled = false
    /// The screenshot hot key is on but another app owns ⌃⌥⌘S.
    @Published var screenshotShortcutTaken = false
    /// 0022 §8; the stored defaults until the coordinator's first snapshot.
    @Published var eyeBreakSettings = EyeBreakSettings(enabled: false, intervalMinutes: 20, lengthSeconds: 20,
                                                       warnSeconds: 10, allowSkip: true, holdOnCall: true)
    /// Settings › Notifications › Alerts (0021 §7).
    @Published var alertSettings = AlertSettings.initial
    /// 0024: copied from `BackupController` by the coordinator.
    @Published var backupKind = BackupController.Kind.off
    @Published var backupFolder: String?
    @Published var backupStatus = ""
    @Published var backupRunning = false
    @Published var backupICloudAvailable = false
    @Published var backupIsScratch = false
    @Published var backupGoogleConfigured = false
    @Published var backupGoogleConnected = false
    @Published var backupGoogleEmail: String?
    var dataPath = ""

    enum WhisperModelState: Equatable {
        case checking, missing
        case downloading(Double)
        case ready(String)
        case failed(String)
    }

    // Own state.
    /// The selected tab's tag: general, notifications, breaks, agents, voice, clickup, data, about.
    @Published var tab = "general"
    @Published var token = ""
    @Published var clickUpBusy = false
    @Published var clickUpMessage: String?
    @Published var googleBusy = false
    @Published var googleMessage: String?
    @Published var whisperModel = WhisperModelState.checking
    private var whisperDownload: Task<Void, Never>?
    @Published var parakeetModel = WhisperModelState.checking
    private var parakeetDownload: Task<Void, Never>?
    @Published var banglaModel = WhisperModelState.checking
    private var banglaDownload: Task<Void, Never>?
    @Published var agents = AgentsStatus.checking
    @Published var agentsBusy = false
    @Published var agentsMessage: String?
    @Published var update: CLIReports.UpdateOutcome?
    @Published var updateBusy = false
    /// Set by the coordinator: only the installed app, never a `--data-dir` instance.
    @Published var uninstallAvailable = false
    @Published var uninstalling = false
    @Published var uninstallMessage: String?

    // Actions, wired by the coordinator.
    var refreshSnapshot: () -> Void = {}
    var toggleLoginItem: () -> Void = {}
    var togglePet: () async -> Void = {}
    var openTerminalSetup: () -> Void = {}
    var enableNotifications: () async -> Void = {}
    var toggleNotifyLongWait: () async -> Void = {}
    var connectClickUp: (String) async throws -> String = { _ in "" }
    var disconnectClickUp: () async -> Void = {}
    var setBackupKind: (BackupController.Kind) -> Void = { _ in }
    var chooseBackupFolder: () -> Void = {}
    var backUpNow: () -> Void = {}
    var showBackupFolder: () -> Void = {}
    var connectGoogleDrive: () async throws -> String = { "" }
    var cancelGoogleConnect: () -> Void = {}
    var disconnectGoogleDrive: () async -> Void = {}
    var exportArchive: () -> Void = {}
    var exportBackup: () -> Void = {}
    var exportSpreadsheet: () -> Void = {}
    var importNotes: () -> Void = {}
    var setUpdateCheck: (Bool) -> Void = { _ in }
    var setVoiceTyping: (Bool) -> Void = { _ in }
    var setScreenshotHotkey: (Bool) -> Void = { _ in }
    var setEyeBreakSettings: (EyeBreakSettings) -> Void = { _ in }
    var setAlertSettings: (AlertSettings) -> Void = { _ in }
    var openNotificationSettings: () -> Void = {}

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    var shortVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    var backupFolderDisplay: String { ((backupFolder ?? "") as NSString).abbreviatingWithTildeInPath }

    var dataPathDisplay: String { (dataPath as NSString).abbreviatingWithTildeInPath }

    /// Called when the window opens.
    func opened() {
        refresh()
        clickUpMessage = nil
        checkWhisperModel()
        checkParakeetModel()
        checkBanglaModel()
        Task { await loadAgents() }
    }

    func refresh() { refreshSnapshot() }

    /// Runs an action, then re-reads the snapshot.
    func perform(_ action: @escaping () async -> Void) {
        Task {
            await action()
            refresh()
        }
    }

    func toggleLogin() {
        toggleLoginItem()
        refresh()
    }

    func showDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dataPath)])
    }

    // MARK: Whisper model (0014)

    func checkWhisperModel() {
        if case .downloading = whisperModel { return }
        Task {
            let kind = await WhisperModelKind.resolved()
            guard let path = await WhisperModel(kind: kind).locate() else {
                if case .downloading = whisperModel { return }
                whisperModel = .missing
                return
            }
            if case .downloading = whisperModel { return }
            whisperModel = .ready(path.path)
        }
    }

    func downloadWhisperModel() {
        guard whisperDownload == nil else { return }
        whisperModel = .downloading(0)
        whisperDownload = Task { [weak self] in
            guard let self else { return }
            let kind = await WhisperModelKind.resolved()
            do {
                try await WhisperModel(kind: kind).download { [weak self] fraction in
                    Task { @MainActor in
                        if case .downloading = self?.whisperModel { self?.whisperModel = .downloading(fraction) }
                    }
                }
                whisperDownload = nil
                whisperModel = .checking
                checkWhisperModel()
            } catch {
                whisperDownload = nil
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                whisperModel = cancelled ? .missing : .failed(error.localizedDescription)
            }
        }
    }

    func cancelWhisperDownload() { whisperDownload?.cancel() }

    func deleteWhisperModel() {
        WhisperModel(kind: .selected).delete()
        Task { await WhisperEngine.shared.unload() }
        whisperModel = .missing
    }

    func showWhisperModel() {
        if case let .ready(path) = whisperModel { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }

    // MARK: Parakeet model

    func checkParakeetModel() {
        if case .downloading = parakeetModel { return }
        Task {
            guard let folder = await ParakeetModel().locate() else {
                if case .downloading = parakeetModel { return }
                parakeetModel = .missing
                return
            }
            if case .downloading = parakeetModel { return }
            parakeetModel = .ready(folder.path)
        }
    }

    func downloadParakeetModel() {
        guard parakeetDownload == nil else { return }
        parakeetModel = .downloading(0)
        parakeetDownload = Task { [weak self] in
            guard let self else { return }
            do {
                try await ParakeetModel().download { [weak self] fraction in
                    Task { @MainActor in
                        if case .downloading = self?.parakeetModel { self?.parakeetModel = .downloading(fraction) }
                    }
                }
                parakeetDownload = nil
                parakeetModel = .checking
                checkParakeetModel()
            } catch {
                parakeetDownload = nil
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                parakeetModel = cancelled ? .missing : .failed(error.localizedDescription)
            }
        }
    }

    func cancelParakeetDownload() { parakeetDownload?.cancel() }

    func deleteParakeetModel() {
        ParakeetModel().delete()
        Task { await ParakeetEngine.shared.unload() }
        parakeetModel = .missing
    }

    func showParakeetModel() {
        if case let .ready(path) = parakeetModel { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }

    // MARK: Bangla model (0026)

    func checkBanglaModel() {
        if case .downloading = banglaModel { return }
        Task {
            guard let files = await BanglaModel().locate() else {
                if case .downloading = banglaModel { return }
                banglaModel = .missing
                return
            }
            if case .downloading = banglaModel { return }
            banglaModel = .ready(files.model.path)
        }
    }

    func downloadBanglaModel() {
        guard banglaDownload == nil else { return }
        banglaModel = .downloading(0)
        banglaDownload = Task { [weak self] in
            guard let self else { return }
            do {
                try await BanglaModel().download { [weak self] fraction in
                    Task { @MainActor in
                        if case .downloading = self?.banglaModel { self?.banglaModel = .downloading(fraction) }
                    }
                }
                banglaDownload = nil
                banglaModel = .checking
                checkBanglaModel()
            } catch {
                banglaDownload = nil
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                banglaModel = cancelled ? .missing : .failed(error.localizedDescription)
            }
        }
    }

    func cancelBanglaDownload() { banglaDownload?.cancel() }

    func deleteBanglaModel() {
        BanglaModel().delete()
        Task { await BanglaEngine.shared.unload() }
        banglaModel = .missing
    }

    func showBanglaModel() {
        if case let .ready(path) = banglaModel { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }

    // MARK: ClickUp (0010)

    func connect() {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            NSSound.beep()
            return
        }
        clickUpBusy = true
        clickUpMessage = "Checking the token with ClickUp…"
        Task {
            do {
                let who = try await connectClickUp(value)
                token = ""
                clickUpMessage = "Signed in as \(who). Direct messages waiting for your reply will appear under “Waiting for you” within a minute."
            } catch {
                clickUpMessage = Self.reason(for: error)
            }
            clickUpBusy = false
            refresh()
        }
    }

    func disconnect() {
        clickUpMessage = nil
        perform { [self] in await disconnectClickUp() }
    }

    // MARK: Google Drive backup (0024 §4)

    func connectGoogle() {
        googleBusy = true
        googleMessage = nil
        Task {
            do {
                let email = try await connectGoogleDrive()
                googleMessage = "Connected as \(email). Backups go to a “Rallo Backups” folder in your Drive."
            } catch {
                googleMessage = Self.googleReason(for: error)
            }
            googleBusy = false
            refresh()
        }
    }

    func cancelGoogle() { cancelGoogleConnect() }

    func disconnectGoogle() {
        googleMessage = nil
        googleBusy = true
        Task {
            await disconnectGoogleDrive()
            googleBusy = false
            refresh()
        }
    }

    private static func googleReason(for error: Error) -> String? {
        switch error {
        case GoogleDriveError.cancelled: nil
        case GoogleDriveError.timedOut: "Google didn’t answer in time. Try again."
        case GoogleDriveError.disabled: "Google Drive is off in instances started with --data-dir."
        case GoogleDriveError.notConfigured: "Google Drive isn’t set up in this build."
        case is GoogleDriveError: "Google didn’t accept the connection. Try again."
        default: "Rallo couldn’t reach Google. Check your connection and try again."
        }
    }

    private static func reason(for error: Error) -> String {
        switch error {
        case ClickUpError.unauthorized:
            "ClickUp didn’t accept that token. Check that you copied all of it (it starts with pk_)."
        case ClickUpError.disabled:
            "ClickUp is off in instances started with --data-dir."
        case is ClickUpError:
            "ClickUp answered with an error. Try again in a moment."
        default:
            "Rallo couldn’t reach ClickUp. Check your connection and try again."
        }
    }

    // MARK: Agents (0007)

    func loadAgents() async {
        let data = await EmbeddedCLI.run(["doctor", "--json"])
        let checks = CLIReports.doctorChecks(data)
        agents = .known(hooks: checks["agent_hooks"], skill: checks["agent_skill"])
    }

    func setupAgents(_ what: String) {
        agentsBusy = true
        agentsMessage = nil
        Task {
            let data = await EmbeddedCLI.run(["setup", what, "--json"])
            let outcome = what == "hooks" ? CLIReports.hooksOutcome(data) : CLIReports.skillOutcome(data)
            switch outcome {
            case let .done(text), let .failed(text): agentsMessage = text
            }
            agentsBusy = false
            await loadAgents()
        }
    }

    // MARK: Updates

    func checkForUpdates() {
        updateBusy = true
        update = nil
        Task {
            update = CLIReports.updateOutcome(await EmbeddedCLI.run(["update", "--check", "--json"]))
            updateBusy = false
        }
    }

    /// `rallo update` quits this app, swaps the bundle, and relaunches, so
    /// it is started and left running rather than awaited.
    func installUpdate() {
        let process = Process()
        process.executableURL = EmbeddedCLI.url
        process.arguments = ["update"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        updateBusy = true
        do {
            try process.run()
        } catch {
            update = .failed("Rallo couldn’t start the update.")
            updateBusy = false
        }
    }

    /// `rallo uninstall` quits this app and removes it, so like the update it
    /// is started and left running rather than awaited.
    func uninstall(deleteNotes: Bool) {
        let process = Process()
        process.executableURL = EmbeddedCLI.url
        process.arguments = ["uninstall", "--yes"] + (deleteNotes ? ["--purge"] : [])
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // On success this app is quit before the CLI exits; still running
        // means it stopped early (say, the final export failed).
        process.terminationHandler = { [weak self] process in
            guard process.terminationStatus != 0 else { return }
            Task { @MainActor in
                self?.uninstalling = false
                self?.uninstallMessage = "Rallo couldn’t uninstall; nothing was removed. Run “rallo uninstall” in Terminal to see why."
            }
        }
        uninstalling = true
        uninstallMessage = nil
        do {
            try process.run()
        } catch {
            uninstalling = false
            NSSound.beep()
        }
    }
}
