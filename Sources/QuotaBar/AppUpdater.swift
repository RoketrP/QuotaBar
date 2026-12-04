import AppKit

#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
enum AppUpdater {
    #if canImport(Sparkle)
    private static let controller = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )
    #endif

    static func start() {
        #if canImport(Sparkle)
        _ = controller
        #endif
    }

    static func checkForUpdates() {
        #if canImport(Sparkle)
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
        #else
        if let url = URL(string: "https://github.com/RoketrP/QuotaBar/releases/latest") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }
}
