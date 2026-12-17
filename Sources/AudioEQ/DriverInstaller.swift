import Foundation

/// Installs / removes the AudioEQ Mic HAL plug-in bundled in the app.
/// macOS shows its own administrator password dialog; the app never sees the password.
enum DriverInstaller {
    static let destination = "/Library/Audio/Plug-Ins/HAL/AudioEQMic.driver"

    static var bundledDriver: URL? {
        Bundle.main.url(forResource: "AudioEQMic", withExtension: "driver")
    }

    /// Read Info.plist directly: Bundle(url:) is unreliable for plug-in bundles and caches its dictionary.
    private static func version(at url: URL) -> String? {
        NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String
    }

    static var bundledVersion: String? { bundledDriver.flatMap(version(at:)) }

    static var installedVersion: String? { version(at: URL(fileURLWithPath: destination)) }

    /// True when a driver is installed but differs from the one shipped in this app.
    static var updateAvailable: Bool {
        guard FileManager.default.fileExists(atPath: destination), let bundled = bundledVersion else { return false }
        return installedVersion != bundled
    }

    enum Failure: LocalizedError {
        case notBundled
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notBundled: return "Le pilote n'est pas inclus dans l'app : reconstruis-la avec ./build.sh."
            case .cancelled: return "Installation annulée."
            case .failed(let msg): return msg
            }
        }
    }

    static func install() async throws {
        guard let src = bundledDriver else { throw Failure.notBundled }
        let dst = shellQuote(destination)
        try await runAsAdmin([
            "rm -rf \(dst)",
            "cp -R \(shellQuote(src.path)) \(dst)",
            "chown -R root:wheel \(dst)",
            "killall -9 coreaudiod",
        ].joined(separator: " && "))
    }

    static func uninstall() async throws {
        try await runAsAdmin("rm -rf \(shellQuote(destination)) && killall -9 coreaudiod")
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs `command` through osascript's `with administrator privileges`, off the main thread.
    private static func runAsAdmin(_ command: String) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            // The command goes in as an argument, so it needs no AppleScript escaping.
            process.arguments = [
                "-e", "on run argv",
                "-e", "do shell script (item 1 of argv) with administrator privileges",
                "-e", "end run",
                command,
            ]
            let errPipe = Pipe()
            process.standardError = errPipe
            process.standardOutput = Pipe()
            process.terminationHandler = { p in
                let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if p.terminationStatus == 0 {
                    cont.resume()
                } else if err.contains("-128") {
                    cont.resume(throwing: Failure.cancelled)
                } else {
                    cont.resume(throwing: Failure.failed(err.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
            do { try process.run() } catch { cont.resume(throwing: error) }
        }
    }
}
