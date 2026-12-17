import CryptoKit
import Foundation
import Ventus

public final class StormglassUsage: @unchecked Sendable {
    public static let defaultDailyLimit = 10
    public static let shared = StormglassUsage()

    static let dayKey = "stormglass.usage.day"
    static let callsKey = "stormglass.usage.calls"
    static let fingerprintKey = "stormglass.usage.key"
    static let quotaKey = "stormglass.usage.quota"
    static let serverCountKey = "stormglass.usage.server.count"
    static let serverDayKey = "stormglass.usage.server.day"

    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    public init(defaults: UserDefaults = VentusAppGroup.defaults, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
    }

    public var dailyLimit: Int {
        lock.withLock { storedQuota ?? Self.defaultDailyLimit }
    }

    public var callsToday: Int {
        lock.withLock { used(on: Self.day(now())) }
    }

    func reserveCall(fingerprint: String) throws {
        try lock.withLock {
            let day = Self.day(now())
            if defaults.string(forKey: Self.fingerprintKey) != fingerprint {
                defaults.set(fingerprint, forKey: Self.fingerprintKey)
                defaults.removeObject(forKey: Self.quotaKey)
                defaults.removeObject(forKey: Self.serverCountKey)
                defaults.set(0, forKey: Self.callsKey)
            }
            if defaults.string(forKey: Self.dayKey) != day {
                defaults.set(day, forKey: Self.dayKey)
                defaults.set(0, forKey: Self.callsKey)
            }
            guard used(on: day) < (storedQuota ?? Self.defaultDailyLimit) else { throw StormglassError.dailyLimitReached }
            defaults.set(defaults.integer(forKey: Self.callsKey) + 1, forKey: Self.callsKey)
        }
    }

    func record(requestCount: Int?, dailyQuota: Int?, fingerprint: String) {
        lock.withLock {
            guard defaults.string(forKey: Self.fingerprintKey) == fingerprint else { return }
            if let dailyQuota, dailyQuota > 0 { defaults.set(dailyQuota, forKey: Self.quotaKey) }
            if let requestCount, requestCount >= 0 {
                defaults.set(requestCount, forKey: Self.serverCountKey)
                defaults.set(Self.day(now()), forKey: Self.serverDayKey)
            }
        }
    }

    func recordExhausted(fingerprint: String) {
        lock.withLock {
            guard defaults.string(forKey: Self.fingerprintKey) == fingerprint else { return }
            defaults.set(storedQuota ?? Self.defaultDailyLimit, forKey: Self.serverCountKey)
            defaults.set(Self.day(now()), forKey: Self.serverDayKey)
        }
    }

    private var storedQuota: Int? {
        defaults.object(forKey: Self.quotaKey) == nil ? nil : defaults.integer(forKey: Self.quotaKey)
    }

    private func used(on day: String) -> Int {
        let local = defaults.string(forKey: Self.dayKey) == day ? defaults.integer(forKey: Self.callsKey) : 0
        let server = defaults.string(forKey: Self.serverDayKey) == day ? defaults.integer(forKey: Self.serverCountKey) : 0
        return max(local, server)
    }

    public static func fingerprint(_ apiKey: String) -> String {
        SHA256.hash(data: Data(apiKey.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func day(_ date: Date) -> String {
        let parts = Calendar.utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

private extension Calendar {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()
}
