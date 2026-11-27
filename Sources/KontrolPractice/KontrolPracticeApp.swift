import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare SwiftPM executable (`swift run`) rather than a .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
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
