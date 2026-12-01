import Foundation

/// Scoped dependencies also allow independent profiles without process-wide mutation.
public enum QuotaEnvironment {
    @TaskLocal public static var home: URL = FileManager.default.homeDirectoryForCurrentUser
    @TaskLocal public static var session: URLSession? = nil
    @TaskLocal public static var defaultsSuite: String? = nil
    public static var defaults: UserDefaults { defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }
    @TaskLocal public static var environment: [String: String] = ProcessInfo.processInfo.environment
    @TaskLocal public static var executableDirectories: [String]? = nil
    @TaskLocal static var storageReader: SafeStorageReader? = nil
}
