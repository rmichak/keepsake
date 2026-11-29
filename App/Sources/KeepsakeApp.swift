import KeepsakeCore
import SwiftUI

@main
struct KeepsakeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Keepsake", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 980, minHeight: 620)
        }
        .defaultSize(width: 1320, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Folder…") { model.pickFolders() }
                    .keyboardShortcut("o")
                Button("Look for New Photos") { model.rescan() }
                    .keyboardShortcut("r")
            }
            CommandGroup(after: .toolbar) {
                Button(model.status.isPaused ? "Resume Background Work" : "Pause Background Work") { model.togglePaused() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Keeps Keepsake alive in the menu bar after its window is closed, with a small menu showing
/// what the background work is doing.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var timer: Timer?

    /// Closing the window leaves Keepsake working from the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "photo.stack", accessibilityDescription: "Keepsake")
        item.button?.toolTip = "Keepsake"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        // The icon fills in while there is work going on.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                let working = AppModel.shared.status.isWorking
                self?.statusItem?.button?.image = NSImage(systemSymbolName: working ? "photo.stack.fill" : "photo.stack", accessibilityDescription: "Keepsake")
            }
        }

        // `-startScreen statusmenu` (testing): report where the icon is, then open its menu.
        if UserDefaults.standard.string(forKey: "startScreen") == "statusmenu" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let button = self?.statusItem?.button else { return }
                let frame = button.window?.frame ?? .zero
                let report = "visible=\(self?.statusItem?.isVisible ?? false) frame=\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height)) screens=\(NSScreen.screens.count)\n"
                try? report.write(toFile: NSTemporaryDirectory() + "keepsake-statusitem.txt", atomically: true, encoding: .utf8)
                button.performClick(nil)
            }
        }
    }

    @MainActor
    func menuNeedsUpdate(_ menu: NSMenu) {
        let model = AppModel.shared
        menu.removeAllItems()
        menu.addItem(withTitle: model.status.headline, action: nil, keyEquivalent: "")
        if model.stats.total > 0 {
            menu.addItem(withTitle: "\(model.stats.total.formatted()) photos and videos in your library", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Keepsake", action: #selector(openKeepsake), keyEquivalent: "").target = self
        menu.addItem(withTitle: model.status.isPaused ? "Resume" : "Pause", action: #selector(togglePaused), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Look for New Photos", action: #selector(rescan), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Keepsake", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func openKeepsake() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            // The window was closed: asking the system to open the app again brings it back.
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }

    @MainActor @objc private func togglePaused() { AppModel.shared.togglePaused() }

    @MainActor @objc private func rescan() { AppModel.shared.rescan() }
}
