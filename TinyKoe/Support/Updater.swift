import AppKit
import Sparkle

/// Thin wrapper around Sparkle's `SPUStandardUpdaterController`.
final class Updater: NSObject {
    static let shared = Updater()

    private var controller: SPUStandardUpdaterController?

    var canCheckForUpdates: Bool {
        controller?.updater.canCheckForUpdates ?? false
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? true }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    func start() {
        guard controller == nil else { return }
        // Guard against running outside a bundled .app (e.g. standalone preview tools)
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        Log.app.info("Sparkle updater started")
    }

    func checkForUpdates() {
        if controller == nil { start() }
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }
}
