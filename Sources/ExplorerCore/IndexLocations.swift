import Foundation

public enum IndexLocations {
    /// ~/Library/Application Support/MacFileExplorer
    public static var supportDirectory: URL {
        #if DEBUG
        // Debug builds can use a separate folder, so a test run never
        // touches the index of the installed app.
        if let dir = ProcessInfo.processInfo.environment["MFE_SUPPORT_DIR"] {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("MacFileExplorer", isDirectory: true)
    }

    public static var cacheURL: URL { supportDirectory.appendingPathComponent("index-v3.bin") }

    /// The command-line tool keeps its own index and Keychain key.
    public static var cliCacheURL: URL { supportDirectory.appendingPathComponent("index-cli-v3.bin") }
}
