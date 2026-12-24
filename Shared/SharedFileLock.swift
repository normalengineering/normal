import Foundation

nonisolated enum SharedFileLock {
    private static let threadKey = "com.normalengineering.normal.SharedFileLock.depths"

    private static var defaultURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: SharedConstants.appGroupID)?
            .appending(path: "shields.lock")
    }

    static func withLock<T>(at url: URL? = nil, _ body: () throws -> T) rethrows -> T? {
        guard let path = (url ?? defaultURL)?.path(percentEncoded: false) else {
            return try body()
        }
        if currentDepth(for: path) > 0 {
            adjustDepth(for: path, by: 1)
            defer { adjustDepth(for: path, by: -1) }
            return try body()
        }

        let descriptor = open(path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { return nil }
        }
        defer { flock(descriptor, LOCK_UN) }

        adjustDepth(for: path, by: 1)
        defer { adjustDepth(for: path, by: -1) }
        return try body()
    }

    private static func currentDepth(for path: String) -> Int {
        let depths = Thread.current.threadDictionary[threadKey] as? [String: Int]
        return depths?[path] ?? 0
    }

    private static func adjustDepth(for path: String, by delta: Int) {
        var depths = (Thread.current.threadDictionary[threadKey] as? [String: Int]) ?? [:]
        let next = (depths[path] ?? 0) + delta
        if next > 0 {
            depths[path] = next
        } else {
            depths.removeValue(forKey: path)
        }
        Thread.current.threadDictionary[threadKey] = depths
    }
}
