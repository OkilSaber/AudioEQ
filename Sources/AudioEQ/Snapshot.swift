import AppKit
import AudioEQCore
import SwiftUI

/// Debug aid: `AudioEQ --snapshot <dir>` renders the menu and each settings page to PNG, then quits.
/// No audio engine is started and the config is never written.
@MainActor
enum Snapshot {
    static func run(state: AppState, to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pages: [(String, SettingsSelection)] = [
            ("eq", .profile(state.currentProfile.id)), ("flat", .profile(EQProfile.flatID)),
            ("devices", .devices), ("general", .general),
        ]
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            render(AnyView(MenuBarView().environment(state)), size: nil, appearance: appearance,
                   to: dir.appendingPathComponent("menu-\(suffix).png"))
            for (name, sel) in pages {
                state.settingsSelection = sel
                render(AnyView(SettingsView().environment(state)), size: CGSize(width: 960, height: 660), appearance: appearance,
                       to: dir.appendingPathComponent("settings-\(name)-\(suffix).png"))
            }
        }
        NSApp.terminate(nil)
    }

    private static func render(_ view: AnyView, size: CGSize?, appearance: NSAppearance.Name, to url: URL) {
        let host = NSHostingView(rootView: view.background(.windowBackground))
        let fitting = size ?? host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: fitting.width, height: fitting.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: fitting)
        window.orderFrontRegardless()
        // Let SwiftUI lay out and run its first update passes.
        for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }
}
