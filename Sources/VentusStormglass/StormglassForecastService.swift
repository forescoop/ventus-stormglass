import Foundation
import OSLog
import Ventus

public enum StormglassError: Error, Equatable {
    case missingAPIKey
    case invalidRequest
    case forbidden
    case dailyLimitReached
    case http(Int)
    case invalidResponse
    case searchUnavailable
    case noSavedForecast
}

public struct StormglassForecastService: ForecastProviding {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let logger = Logger(subsystem: "org.forescoop.ventus", category: "Stormglass")

    private let apiKey: @Sendable () -> String?
    private let cache: StormglassCache
    private let usage: StormglassUsage
    private let now: @Sendable () -> Date
    private let delays: [Duration]
    private let transport: Transport

    public init(
        apiKey: @escaping @Sendable () -> String?,
        cache: StormglassCache = .shared,
        usage: StormglassUsage = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        delays: [Duration] = [.seconds(2)],
        transport: @escaping Transport = urlSessionTransport
    ) {
        self.apiKey = apiKey
        self.cache = cache
        self.usage = usage
        self.now = now
        self.delays = delays
        self.transport = transport
    }

    public static let providerID = "stormglass"
    public static let attribution = "Data from Stormglass"
    public static let attributionURL = URL(string: "https://stormglass.io")!
    public static let apiKeyURL = URL(string: "https://dashboard.stormglass.io/register")!

    public static let option = option(apiKey: { ForecastProviderKeys.apiKey(for: providerID) })

    public static func option(apiKey: @escaping @Sendable () -> String?) -> ForecastProviderOption {
        ForecastProviderOption(
            id: providerID,
            name: "Stormglass",
            requiresAPIKey: true,
            isMixable: false,
            apiKeyURL: apiKeyURL,
            usage: { ForecastProviderUsage(calls: StormglassUsage.shared.callsToday, limit: StormglassUsage.shared.dailyLimit) }
        ) { StormglassForecastService(apiKey: apiKey) }
    }

    public var providerName: String { "Stormglass" }
    public var providerShortName: String { "SG" }
    public var availableModels: [ForecastModelInfo] {
        StormglassModel.catalog.map { ForecastModelInfo(id: $0.id, name: $0.name, provider: $0.provider, summary: $0.summary) }
    }
    public var defaultModelIDs: [String] { StormglassModel.defaultModels }
    public var callsToday: Int { usage.callsToday }
    public var dailyLimit: Int { usage.dailyLimit }

    public func forecast(at location: ForecastLocation, modelIDs: [String]) async throws -> SpotForecast? {
        guard let map = try await forecastMap(at: location) else { return nil }
        return try SpotForecast(map: map)
    }

    public func modelForecasts(at location: ForecastLocation, modelIDs: [String]) async throws -> [SpotForecast] {
        guard let map = try await forecastMap(at: location) else { return [] }
        return [try SpotForecast(map: map)].compactMap { $0 }
    }

    public func searchPlaces(_ query: String) async throws -> [ForecastLocation] {
        throw StormglassError.searchUnavailable
    }

    private func forecastMap(at location: ForecastLocation) async throws -> [String: Any]? {
        guard let key = apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            Self.logger.error("No API key")
            throw StormglassError.missingAPIKey
        }
        guard let url = StormglassForecastTranslator.forecastURL(latitude: location.latitude, longitude: location.longitude) else {
            Self.logger.error("No forecast request URL for \(location.latitude, privacy: .private), \(location.longitude, privacy: .private)")
            throw StormglassError.invalidRequest
        }
        let (data, fetchedAt) = try await forecast(url, key: key)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Self.logger.error("Forecast response is not a JSON object (\(data.count, privacy: .public) bytes): \(Self.preview(data), privacy: .private)")
            throw StormglassError.invalidResponse
        }
        let map = StormglassForecastTranslator.spotForecastMap(
            response: object,
            spotID: location.spotID ?? "0",
            name: location.name.isEmpty ? nil : location.name,
            country: location.country,
            coordinate: (location.latitude, location.longitude),
            timeZone: location.timeZone
        )
        guard var map else {
            Self.logger.error("No usable forecast hours (\(data.count, privacy: .public) bytes): \(Self.preview(data), privacy: .private)")
            return nil
        }
        if var models = map["forecast"] as? [String: Any] {
            for (id, info) in models {
                guard var info = info as? [String: Any] else { continue }
                info["retrieved_at"] = Int(fetchedAt.timeIntervalSince1970)
                models[id] = info
            }
            map["forecast"] = models
        }
        return map
    }

    func forecast(_ url: URL, key: String) async throws -> (Data, Date) {
        if let entry = await cache.fresh(for: url, now: now()) { return (entry.body, entry.date) }
        if ForecastCallPolicy.usesOnlySavedLimitedData {
            guard let saved = await cache.staleEntry(for: url, now: now()) else { throw StormglassError.noSavedForecast }
            return (saved.body, saved.date)
        }
        do {
            let data = try await fetch(url, key: key)
            let fetchedAt = now()
            await cache.store(data, for: url, now: fetchedAt)
            return (data, fetchedAt)
        } catch {
            if let stale = await cache.staleEntry(for: url, now: now()), Self.canUseStale(after: error) {
                Self.logger.info("Using the last Stormglass forecast after \(Self.describe(error), privacy: .public)")
                return (stale.body, stale.date)
            }
            if case StormglassError.dailyLimitReached = error {
                throw ForecastProviderLimitError(
                    providerID: Self.providerID,
                    providerName: providerName,
                    dailyLimit: usage.dailyLimit,
                    resetsAt: ForecastProviderLimitError.nextUTCMidnight(after: now())
                )
            }
            throw error
        }
    }

    func fetch(_ url: URL, key: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let fingerprint = StormglassUsage.fingerprint(key)
        do {
            try usage.reserveCall(fingerprint: fingerprint)
        } catch {
            Self.logger.error("Daily Stormglass call budget reached (\(usage.callsToday, privacy: .public) of \(usage.dailyLimit, privacy: .public))")
            throw error
        }
        do {
            return try await Self.retrying(delays: delays) {
                let (data, response) = try await transport(request)
                let meta = Self.meta(data)
                usage.record(requestCount: meta.requestCount, dailyQuota: meta.dailyQuota, fingerprint: fingerprint)
                guard (200..<300).contains(response.statusCode) else {
                    Self.logger.error("HTTP \(response.statusCode, privacy: .public): \(Self.preview(data), privacy: .private) for \(url.absoluteString, privacy: .private)")
                    if response.statusCode == 402 { usage.recordExhausted(fingerprint: fingerprint) }
                    throw Self.error(status: response.statusCode)
                }
                return data
            }
        } catch let error as StormglassError {
            throw error
        } catch {
            Self.logger.error("Request failed: \(Self.describe(error), privacy: .public) for \(url.absoluteString, privacy: .private)")
            throw error
        }
    }

    static func meta(_ data: Data) -> (requestCount: Int?, dailyQuota: Int?) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = object["meta"] as? [String: Any] else { return (nil, nil) }
        return ((meta["requestCount"] as? NSNumber)?.intValue, (meta["dailyQuota"] as? NSNumber)?.intValue)
    }

    static func canUseStale(after error: Error) -> Bool {
        switch error {
        case StormglassError.dailyLimitReached, StormglassError.http, StormglassError.invalidResponse: true
        case is URLError: true
        default: false
        }
    }

    static func error(status: Int) -> StormglassError {
        switch status {
        case 401, 403: .forbidden
        case 402, 429: .dailyLimitReached
        default: .http(status)
        }
    }

    static func preview(_ data: Data, limit: Int = 300) -> String {
        String(decoding: data.prefix(limit), as: UTF8.self)
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? StormglassError { return "\(error)" }
        let nsError = error as NSError
        return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
    }

    public static let urlSessionTransport: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StormglassError.invalidResponse }
        return (data, http)
    }

    static func isRetryable(_ error: Error) -> Bool {
        if case StormglassError.http(let code) = error { return (500..<600).contains(code) }
        return (error as? URLError)?.code == .timedOut
    }

    static func retrying<T>(delays: [Duration] = [.seconds(2)], _ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                guard isRetryable(error), attempt < delays.count else { throw error }
                try await Task.sleep(for: delays[attempt])
                attempt += 1
            }
        }
    }
}
