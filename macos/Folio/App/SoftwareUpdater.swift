import AppKit
import Foundation
import Observation
import Sparkle

/// In-app updates through Sparkle. The feed is the `appcast.xml` attached to the newest GitHub release
/// (`SUFeedURL` in Info.plist); every archive is verified against `SUPublicEDKey` before it is installed.
/// Sparkle's standard windows handle the rest: release notes, download progress, "安装并重新启动".
///
///   -FolioUpdateFeedURL <url>   reads the feed from another address (testing a release locally)
@Observable
final class SoftwareUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var observation: NSKeyValueObservation?
    private(set) var canCheckForUpdates = false

    /// An update found by a scheduled check, waiting for the user: the 更新 button at the windows' lower left shows it
    /// (Sparkle's gentle reminders) instead of an alert popping up while they read.
    struct PendingUpdate: Equatable {
        var version: String
        /// Downloaded in the background: one click restarts Folio into it.
        var isDownloaded: Bool
    }
    private(set) var pendingUpdate: PendingUpdate?
    /// The version whose card over a window's content was put away (× on it); the one in the sidebar stays.
    var dismissedCard: String?
    @ObservationIgnored private var timer: Timer?

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        if let version = UserDefaults.standard.string(forKey: "FolioPreviewPendingUpdate") {
            pendingUpdate = PendingUpdate(version: version, isDownloaded: UserDefaults.standard.bool(forKey: "FolioPreviewPendingUpdateDownloaded"))
        }
        // UI tests and screenshot runs never talk to the update server, unless they test an update feed.
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "FolioUITesting") || defaults.string(forKey: "FolioUpdateFeedURL") != nil else { return }
        controller.startUpdater()
        observation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated { self?.canCheckForUpdates = updater.canCheckForUpdates }
        }
        // While Folio stays open (for days, often), updates are looked for as it is used, not only at launch: every
        // quarter of an hour, and on coming back to Folio or waking the Mac when the last look is that old. (Sparkle's
        // own schedule allows no less than an hour.)
        let interval = Self.checkInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkInBackgroundIfDue() }
        }
        timer.tolerance = interval / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // And soon after launch, however recent the last look: what it found is not kept between launches.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.checkInBackgroundIfDue(minimumInterval: 0) }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkInBackgroundIfDue() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // The network takes a moment to come back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self?.checkInBackgroundIfDue() }
        }
    }

    /// `-FolioUpdateCheckInterval <seconds>` shortens it for tests.
    private static var checkInterval: TimeInterval {
        let chosen = UserDefaults.standard.double(forKey: "FolioUpdateCheckInterval")
        return chosen > 0 ? chosen : 15 * 60
    }

    /// A quiet check (the result shows in the sidebar, never as an alert) when the last one is old enough.
    func checkInBackgroundIfDue(minimumInterval: TimeInterval = checkInterval * 0.8) {
        guard updater.automaticallyChecksForUpdates, updater.canCheckForUpdates, !updater.sessionInProgress,
              pendingUpdate == nil else { return }
        if let last = updater.lastUpdateCheckDate, abs(Date().timeIntervalSince(last)) < minimumInterval { return }
        updater.checkForUpdatesInBackground()
    }

    private var updater: SPUUpdater { controller.updater }

    /// Stored by Sparkle in the app's defaults (`SUEnableAutomaticChecks`).
    var automaticallyChecks: Bool {
        get { access(keyPath: \.automaticallyChecks); return updater.automaticallyChecksForUpdates }
        set { withMutation(keyPath: \.automaticallyChecks) { updater.automaticallyChecksForUpdates = newValue } }
    }

    /// Downloads in the background and installs when Folio quits (`SUAutomaticallyUpdate`).
    var automaticallyDownloads: Bool {
        get { access(keyPath: \.automaticallyDownloads); return updater.automaticallyDownloadsUpdates }
        set { withMutation(keyPath: \.automaticallyDownloads) { updater.automaticallyDownloadsUpdates = newValue } }
    }

    /// "1.2.0 (148)"
    /// "2.0.1": the version people know (`-FolioPreviewVersion` stands in for a release's in screenshots).
    static var shortVersion: String {
        UserDefaults.standard.string(forKey: "FolioPreviewVersion")
            ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    static var versionDescription: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    @objc func checkForUpdates(_ sender: Any?) {
        controller.checkForUpdates(sender)
    }

    // MARK: SPUStandardUserDriverDelegate (gentle reminders)

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        // Folio shows it: the 更新 button waits in the toolbar until the user clicks it.
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !state.userInitiated else { return }
        pendingUpdate = PendingUpdate(version: update.displayVersionString, isDownloaded: state.stage != .notDownloaded)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        pendingUpdate = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        pendingUpdate = nil
    }

    // MARK: SPUUpdaterDelegate

    /// With 自动下载 on, Sparkle downloads without a word and installs at quit: the 更新 button says so too, and a click on
    /// it restarts Folio into the update.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let update = PendingUpdate(version: item.displayVersionString, isDownloaded: true)
        // After Sparkle has closed its session, which would take the button away.
        DispatchQueue.main.async { self.pendingUpdate = update }
        return false
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        UserDefaults.standard.string(forKey: "FolioUpdateFeedURL")
    }

    /// Development builds only check when asked, so they don't keep offering the published release.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        #if DEBUG
        if updateCheck != .updates, UserDefaults.standard.string(forKey: "FolioUpdateFeedURL") == nil {
            throw NSError(domain: "com.nnqc.Folio.update", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "开发版本不自动检查更新")])
        }
        #endif
    }
}
