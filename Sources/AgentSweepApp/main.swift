import AgentSweepCore
import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar only (also when run unbundled with `swift run`).
        NSApp.setActivationPolicy(.accessory)
    }
}

struct AgentSweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(model: model,
                            openCleanup: {
                                openWindow(id: "cleanup")
                                NSApp.activate(ignoringOtherApps: true)
                            },
                            quit: { NSApp.terminate(nil) })
                .onAppear { model.start() }
        } label: {
            MenuLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("Review cleanup", id: "cleanup") {
            CleanupView(model: model)
        }
        .windowResizability(.contentSize)
    }
}

/// The menu-bar icon. Starts the periodic scan as soon as the app is up.
struct MenuLabel: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Image(systemName: model.recentAlerts.isEmpty ? "internaldrive" : "exclamationmark.triangle.fill")
            .task { model.start() }
    }
}

/// `--render-menu FILE.png [--dark]` / `--render-cleanup FILE.png`: draw a view of the
/// current scan to a PNG and exit (for screenshots; use AGENTSWEEP_HOME for a fake home).
@MainActor
func render(_ args: [String]) -> Bool {
    guard let flag = args.firstIndex(where: { $0 == "--render-menu" || $0 == "--render-cleanup" }),
          flag + 1 < args.count else { return false }
    let out = URL(fileURLWithPath: args[flag + 1])
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.appearance = NSAppearance(named: args.contains("--dark") ? .darkAqua : .aqua)
    let model = AppModel()
    model.scanForRender()
    let root: AnyView = args[flag] == "--render-menu"
        ? AnyView(MenuContentView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        : AnyView(CleanupView(model: model).frame(width: 600, height: 460).background(Color(nsColor: .windowBackgroundColor)))
    let hosting = NSHostingView(rootView: root)
    hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
    let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return true }
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: out)
        print("wrote \(out.path) (\(Int(hosting.bounds.width))x\(Int(hosting.bounds.height)) pt)")
    }
    return true
}

let arguments = CommandLine.arguments
if !(MainActor.assumeIsolated { render(arguments) }) {
    AgentSweepApp.main()
}
