import AppKit
import ScriptingBridge

enum ChromePageLauncher {
    private enum LaunchError: LocalizedError {
        case ambiguousApplication
        case markerNotFound
        case automationDenied
        case automationFailed

        var errorDescription: String? {
            switch self {
            case .ambiguousApplication:
                "More than one Google Chrome process is running."
            case .markerNotFound:
                "Chrome did not expose a unique launch tab in time."
            case .automationDenied:
                "Allow Browser Profile Router to control Google Chrome in System Settings → Privacy & Security → Automation."
            case .automationFailed:
                "Chrome Automation could not navigate the launch tab."
            }
        }
    }

    static func open(_ url: URL, with command: LaunchCommand) throws {
        _ = try chromeProcessID()
        let marker = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("browser-profile-router-\(UUID().uuidString).html")
        try Data("<!doctype html><title>Opening Chrome page…</title>".utf8)
            .write(to: marker, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: marker) }

        // Chrome filters internal pages from its desktop command line. Use the
        // profile-bound launch tab to identify the only tab we may navigate.
        let launch = LaunchCommand(
            executable: command.executable,
            arguments: Array(command.arguments.dropLast()) + [marker.absoluteString]
        )
        try launch.start()

        let deadline = ProcessInfo.processInfo.systemUptime + 8
        repeat {
            if let processID = try chromeProcessID(),
               try navigate(marker: marker, to: url, processID: processID) {
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw LaunchError.markerNotFound
    }

    private static func chromeProcessID() throws -> pid_t? {
        let browsers = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
        guard browsers.count <= 1 else { throw LaunchError.ambiguousApplication }
        return browsers.first.flatMap { $0.isFinishedLaunching ? $0.processIdentifier : nil }
    }

    static func navigate(marker: URL, to destination: URL, processID: pid_t) throws -> Bool {
        guard let chrome = SBApplication(processIdentifier: processID) else { return false }
        let observer = AutomationError()
        chrome.delegate = observer
        chrome.timeout = 120
        defer { chrome.delegate = nil }

        guard let windows = try observer.snapshot(chrome.value(forKey: "windows") as? SBElementArray) else {
            return false
        }
        var match: (tabs: SBElementArray, id: String)?
        for window in windows {
            let tabs = window.value(forKey: "tabs") as? SBElementArray
            guard let snapshot = try observer.snapshot(tabs), let tabs else {
                return false
            }
            for tab in snapshot where tab.value(forKey: "URL") as? String == marker.absoluteString {
                guard match == nil, let id = tab.value(forKey: "id") as? String else {
                    throw LaunchError.automationFailed
                }
                match = (tabs, id)
            }
        }
        try observer.check()
        guard let match,
              let tab = match.tabs.object(withID: match.id) as? SBObject,
              tab.value(forKey: "URL") as? String == marker.absoluteString else {
            try observer.check()
            return false
        }
        tab.setValue(destination.absoluteString, forKey: "URL")
        try observer.check()
        return true
    }

    private final class AutomationError: NSObject, SBApplicationDelegate {
        private var code: Int?

        func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: any Error) -> Any? {
            code = (error as NSError).code
            return nil
        }

        func snapshot(_ elements: SBElementArray?) throws -> [SBObject]? {
            // Fast enumeration reads a live collection in batches. Fetch the
            // whole list before iterating so a later batch cannot go out of bounds.
            let objects = elements?.get()
            try check()
            return objects as? [SBObject]
        }

        func check() throws {
            guard let code else { return }
            if code == -1743 { throw LaunchError.automationDenied }
            throw LaunchError.automationFailed
        }
    }
}
