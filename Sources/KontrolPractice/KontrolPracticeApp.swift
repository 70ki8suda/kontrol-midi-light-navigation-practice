import AppKit
import KontrolPracticeCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel? {
        didSet { flushPendingFiles() }
    }
    /// Files handed over (Finder "Open With", `open -a`) before the window and model exist.
    private var pendingFiles: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingFiles += urls.filter { LaunchSong.isMIDIPath($0.lastPathComponent) }
        flushPendingFiles()
        // When launched *to open a file*, AppKit skips the initial window; make sure one exists.
        DispatchQueue.main.async { Self.ensureWindow() }
    }

    /// Opens the main window through SwiftUI's own File ▸ New Window item (⌘N) if none is visible.
    @MainActor static func ensureWindow() {
        guard !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }),
              let file = NSApp.mainMenu?.items.first(where: { $0.submenu?.items.contains { $0.keyEquivalent == "n" } == true })?.submenu,
              let index = file.items.firstIndex(where: { $0.keyEquivalent == "n" && $0.keyEquivalentModifierMask == .command })
        else { return }
        file.performActionForItem(at: index)
    }

    private func flushPendingFiles() {
        guard let model, !pendingFiles.isEmpty else { return }
        let files = pendingFiles
        pendingFiles.removeAll()
        MainActor.assumeIsolated { files.forEach(model.openMIDIFile) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare SwiftPM executable (`swift run`) rather than a .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // SwiftUI skips its initial window when launched with a file argument or to open a file.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Self.ensureWindow() }
        if let path = ProcessInfo.processInfo.environment["KONTROL_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { Self.snapshot(to: path) }
        }
    }

    /// Development aid: render our own window to a PNG (no screen-recording permission needed), then quit.
    @MainActor static func snapshot(to path: String) {
        defer { NSApp.terminate(nil) }
        guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        // Leave the keyboard dark and silent.
        MainActor.assumeIsolated { model?.shutdown() }
    }
}

@main
struct KontrolPracticeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Kontrol Light Navigation Practice") {
            ContentView()
                .environmentObject(model)
                .onAppear { delegate.model = model }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Start / Stop") { model.isRunning ? model.stop() : model.start() }
                    .keyboardShortcut("p", modifiers: [.command])
                Button("Reset") { model.reset() }
                    .keyboardShortcut("r", modifiers: [.command])
            }
        }
    }
}
