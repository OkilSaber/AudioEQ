import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()

    private var termSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            if CommandLine.arguments.contains("--demo") { state.loadDemo() } else { state.loadForSnapshot() }
            Snapshot.run(state: state, to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            return
        }
        state.start()
        // SIGTERM (pkill, logout) skips applicationWillTerminate: quit cleanly so shutdown() runs.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { NSApp.terminate(nil) }
        src.resume()
        termSource = src
    }

    func applicationWillTerminate(_ notification: Notification) {
        state.shutdown()
    }
}

@main
struct AudioEQApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView().environment(delegate.state)
        } label: {
            Image(systemName: delegate.state.config.eqEnabled ? "slider.vertical.3" : "speaker.wave.2")
        }
        .menuBarExtraStyle(.window)

        Window("AudioEQ", id: "settings") {
            SettingsView()
                .environment(delegate.state)
                .frame(minWidth: 860, minHeight: 600)
        }
        .windowResizability(.contentMinSize)
    }
}
