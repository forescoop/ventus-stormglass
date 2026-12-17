import CryptoKit
import Foundation
import Ventus

public actor StormglassCache {
    public struct Entry: Sendable, Equatable, Codable {
        public let date: Date
        public let body: Data
    }

    public static let freshLifetime: TimeInterval = 3600
    public static let staleLifetime: TimeInterval = 24 * 3600
    public static let shared = StormglassCache(directory: defaultDirectory)

    public static var defaultDirectory: URL? {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: VentusAppGroup.identifier)?
            .appending(path: "Library/Caches", directoryHint: .isDirectory)
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        return base?.appending(path: "stormglass", directoryHint: .isDirectory)
    }

    private let directory: URL?
    private var entries = [URL: Entry]()

    public init(directory: URL? = nil) {
        self.directory = directory
    }

    public func forecast(for url: URL, now: Date) -> Data? {
        fresh(for: url, now: now)?.body
    }

    public func stale(for url: URL, now: Date) -> Data? {
        staleEntry(for: url, now: now)?.body
    }

    public func fresh(for url: URL, now: Date) -> Entry? {
        guard let entry = entry(for: url), entry.date <= now, now.timeIntervalSince(entry.date) < Self.freshLifetime else { return nil }
        return entry
    }

    public func staleEntry(for url: URL, now: Date) -> Entry? {
        guard let entry = entry(for: url), now.timeIntervalSince(entry.date) < Self.staleLifetime else { return nil }
        return entry
    }

    public func store(_ data: Data, for url: URL, now: Date) {
        let entry = Entry(date: now, body: data)
        entries = entries.filter { now.timeIntervalSince($0.value.date) < Self.staleLifetime }
        entries[url] = entry
        guard let file = file(for: url), let encoded = try? JSONEncoder().encode(entry) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoded.write(to: file, options: .atomic)
    }

    public func removeAll() {
        entries.removeAll()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func entry(for url: URL) -> Entry? {
        if let entry = entries[url] { return entry }
        guard let file = file(for: url), let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        entries[url] = entry
        return entry
    }

    private func file(for url: URL) -> URL? {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory?.appending(path: "\(name).json")
    }
}
