import Foundation

enum LaunchAgentManager {
    static let label = "com.smileplus.HomeNetWatch"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ enabled: Bool) throws {
        let fm = FileManager.default
        if enabled {
            let dir = plistURL.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)

            // Prefer installed /Applications/HomeNetWatch.app binary if present, else current executable
            let installedExec = "/Applications/HomeNetWatch.app/Contents/MacOS/HomeNetWatch"
            let execPath = fm.isExecutableFile(atPath: installedExec)
                ? installedExec
                : (Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0])

            let plist: [String: Any] = [
                "Label": label,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive"
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } else {
            if fm.fileExists(atPath: plistURL.path) {
                try fm.removeItem(at: plistURL)
            }
        }
    }
}
