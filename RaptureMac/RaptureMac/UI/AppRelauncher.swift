import AppKit

/// Quits and reopens the app. A running process never sees a Full Disk Access
/// grant made after it started, so after granting FDA the app must relaunch;
/// macOS sometimes offers "Quit & Reopen" itself, and when it doesn't (or the
/// user clicked "Later") this is the button that does it.
@MainActor
enum AppRelauncher {
    /// Set at launch. True when an update is ready and does the restart itself.
    static var restartsForAnUpdate: () -> Bool = { false }

    static func relaunch() {
        guard !restartsForAnUpdate() else { return }
        reopen(Bundle.main.bundlePath, after: ProcessInfo.processInfo.processIdentifier)
        NSApp.terminate(nil)
    }

    /// Opens `app` once the process `pid` is gone. Opening it earlier only
    /// brings the old one to the front, and then nothing is left. Gives up
    /// after two minutes, so that a much later quit doesn't open it again.
    static func reopen(_ app: String, after pid: Int32, with opener: String = "/usr/bin/open") {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Everything travels as an argument, never spliced into the script text.
        task.arguments = ["-c", """
            tries=0
            while /bin/kill -0 "$1" 2>/dev/null; do
                tries=$((tries + 1))
                [ "$tries" -gt 600 ] && exit 0
                sleep 0.2
            done
            "$2" "$0"
            """, app, String(pid), opener]
        try? task.run()
    }
}
