import XCTest
@testable import Ventus
@testable import VentusStormglass

final class StormglassForecastServiceTests: XCTestCase {
    private let bariloche = ForecastLocation(latitude: -41.13, longitude: -71.31, name: "Bariloche", region: "Río Negro", country: "Argentina", timeZone: "America/Argentina/Salta")
    private let start = Date(timeIntervalSince1970: 1_797_465_600)

    private var suites = [String]()
    private var directories = [URL]()

    override func tearDown() {
        suites.forEach { UserDefaults().removePersistentDomain(forName: $0) }
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        suites.removeAll()
        directories.removeAll()
        super.tearDown()
    }

    static let fixture = """
    {
      "hours": [
        {
          "time": "2026-12-17T00:00:00+00:00",
          "windSpeed": {"sg": 5.0},
          "gust": {"sg": 8.0},
          "windDirection": {"sg": 270.0},
          "airTemperature": {"sg": 12.5},
          "precipitation": {"sg": 0.4},
          "cloudCover": {"sg": 75.0},
          "humidity": {"sg": 60.2},
          "pressure": {"sg": 1012.3},
          "waveHeight": {"sg": 1.4},
          "wavePeriod": {"sg": 9.0},
          "waveDirection": {"sg": 250.0},
          "windWaveHeight": {"sg": 0.6},
          "windWavePeriod": {"sg": 4.0},
          "windWaveDirection": {"sg": 265.0},
          "swellHeight": {"sg": 1.1},
          "swellPeriod": {"sg": 12.0},
          "swellDirection": {"sg": 240.0},
          "waterTemperature": {"sg": 11.5}
        },
        {
          "time": "2026-12-17T01:00:00+00:00",
          "windSpeed": {"sg": 6.0},
          "gust": {"noaa": 9.0},
          "windDirection": {"sg": 280.0},
          "airTemperature": {"sg": 12.0}
        },
        {
          "time": "2026-12-17T02:00:00+00:00",
          "windSpeed": {"sg": -999},
          "airTemperature": {"sg": 11.0}
        }
      ],
      "meta": {"dailyQuota": 10, "requestCount": 1, "lat": -41.13, "lng": -71.31}
    }
    """

    private func usage(clock: Clock) -> StormglassUsage {
        let name = "StormglassTests.\(UUID().uuidString)"
        suites.append(name)
        return StormglassUsage(defaults: UserDefaults(suiteName: name)!, now: { clock.now })
    }

    private func directory() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "stormglass-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        directories.append(url)
        return url
    }

    private static func response(_ url: URL?, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url ?? URL(string: "https://api.stormglass.io")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
    }

    private func service(
        key: String? = "secret-key-123",
        cache: StormglassCache = StormglassCache(),
        clock: Clock? = nil,
        usage: StormglassUsage? = nil,
        recorder: RequestRecorder,
        status: @escaping @Sendable () -> Int = { 200 },
        body: @escaping @Sendable (Int) -> Data = { code in
            code == 200 ? Data(StormglassForecastServiceTests.fixture.utf8) : Data(#"{"errors":{"key":"API Quota Exceeded"},"meta":{"dailyQuota":10,"requestCount":10}}"#.utf8)
        }
    ) -> StormglassForecastService {
        let clock = clock ?? Clock(start)
        let usage = usage ?? self.usage(clock: clock)
        return StormglassForecastService(apiKey: { key }, cache: cache, usage: usage, now: { clock.now }, delays: [.zero]) { request in
            await recorder.append(request)
            let code = status()
            return (body(code), Self.response(request.url, code))
        }
    }

    func testForecastSendsTheKeyOnlyInTheHeader() async throws {
        let recorder = RequestRecorder()
        let service = service(recorder: recorder)
        let result = try await service.forecast(at: bariloche, modelIDs: ["stormglass"])
        let spot = try XCTUnwrap(result)
        XCTAssertEqual(spot.spotname, "Bariloche")
        XCTAssertEqual(spot.country, "Argentina")
        XCTAssertEqual(spot.forecast?.windSpeed(hh: "0"), 9.7)
        let requests = await recorder.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "secret-key-123")
        let url = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertFalse(url.contains("secret"))
        XCTAssertTrue(url.hasPrefix("https://api.stormglass.io/v2/weather/point?"))
        let items = URLComponents(string: url)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "lat" }?.value, "-41.130")
        XCTAssertEqual(items.first { $0.name == "lng" }?.value, "-71.310")
        XCTAssertEqual(items.first { $0.name == "source" }?.value, "sg")
        XCTAssertEqual(items.first { $0.name == "params" }?.value?.split(separator: ",").count, StormglassForecastTranslator.params.count)
    }

    func testTranslatesWindWeatherAndWaves() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.fixture.utf8)) as? [String: Any])
        let map = try XCTUnwrap(StormglassForecastTranslator.spotForecastMap(response: object, name: "Bariloche", country: "Argentina", coordinate: (-41.13, -71.31), timeZone: "America/Argentina/Salta"))
        let info = try XCTUnwrap((map["forecast"] as? [String: Any])?["stormglass"] as? [String: Any])
        func value(_ type: TypeOfWeather, _ hour: String) -> Double? {
            ((info[type.rawValue] as? [String: Any])?[hour] as? NSNumber)?.doubleValue
        }
        XCTAssertEqual(info["initstamp"] as? Int, 1_797_465_600)
        XCTAssertEqual(value(.WINDSPD, "0"), 9.7)
        XCTAssertEqual(value(.WINDSPD, "1"), 11.7)
        XCTAssertNil(value(.WINDSPD, "2"))
        XCTAssertEqual(value(.GUST, "0"), 15.6)
        XCTAssertEqual(value(.GUST, "1"), 17.5)
        XCTAssertEqual(value(.WINDDIR, "0"), 270)
        XCTAssertEqual((info[TypeOfWeather.WINDIRNAME.rawValue] as? [String: Any])?["0"] as? String, "W")
        XCTAssertEqual(value(.TMP, "2"), 11)
        XCTAssertEqual(value(.APCP1, "1"), 0.4)
        XCTAssertEqual(value(.TCDC, "0"), 75)
        XCTAssertEqual(value(.RH, "0"), 60)
        XCTAssertEqual(value(.SLP, "0"), 1012.3)
        XCTAssertEqual(value(.HTSGW, "0"), 1.4)
        XCTAssertEqual(value(.PERPW, "0"), 9)
        XCTAssertEqual(value(.DIRPW, "0"), 250)
        XCTAssertEqual(value(.WVHGT, "0"), 0.6)
        XCTAssertEqual(value(.WVPER, "0"), 4)
        XCTAssertEqual(value(.WVDIR, "0"), 265)
        XCTAssertEqual(value(.SWELLHGT, "0"), 1.1)
        XCTAssertEqual(value(.SWELLPER, "0"), 12)
        XCTAssertEqual(value(.SWELLDIR, "0"), 240)
        XCTAssertEqual(value(.WTMP, "0"), 11.5)
        XCTAssertNil(value(.HTSGW, "1"))
        XCTAssertEqual(map["tz"] as? String, "America/Argentina/Salta")
        XCTAssertEqual(map["gmt_hour_offset"] as? Int, -3)
        let spot = try XCTUnwrap(try SpotForecast(map: map))
        XCTAssertEqual(spot.forecast?.waveHeight(hh: "0"), 1.4)
        XCTAssertEqual(spot.forecast?.wavePeriod(hh: "0"), 9)
        XCTAssertEqual(spot.forecast?.waveDirection(hh: "0"), 250)
    }

    func testMissingKeyNeverCallsTheNetwork() async throws {
        let recorder = RequestRecorder()
        await XCTAssertThrowsAsync(try await service(key: "  ", recorder: recorder).forecast(at: bariloche, modelIDs: []), StormglassError.missingAPIKey)
        await XCTAssertThrowsAsync(try await service(key: nil, recorder: recorder).forecast(at: bariloche, modelIDs: []), StormglassError.missingAPIKey)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 0)
    }

    func testARejectedKeyIsNotRetried() async throws {
        let recorder = RequestRecorder()
        await XCTAssertThrowsAsync(try await service(recorder: recorder, status: { 403 }).forecast(at: bariloche, modelIDs: []), StormglassError.forbidden)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 1)
    }

    func testServerErrorsAreRetriedOnce() async throws {
        let recorder = RequestRecorder()
        let counter = Counter()
        let service = service(recorder: recorder, status: { counter.next() == 1 ? 503 : 200 })
        let spot = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertNotNil(spot)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 2)
        let failing = RequestRecorder()
        await XCTAssertThrowsAsync(try await self.service(recorder: failing, status: { 500 }).forecast(at: bariloche, modelIDs: []), StormglassError.http(500))
        let failed = await failing.requests.count
        XCTAssertEqual(failed, 2)
    }

    func testAFreshForecastIsReusedForAnHour() async throws {
        let recorder = RequestRecorder()
        let clock = Clock(start)
        let service = service(clock: clock, recorder: recorder)
        let first = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(first?.forecast?.retrievedAt, start)
        clock.now = start.addingTimeInterval(3600 - 1)
        let cached = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(cached?.forecast?.retrievedAt, start)
        var count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        clock.now = start.addingTimeInterval(3600)
        let refreshed = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(refreshed?.forecast?.retrievedAt, clock.now)
        count = await recorder.requests.count
        XCTAssertEqual(count, 2)
    }

    private func limit(at date: Date) -> ForecastProviderLimitError {
        ForecastProviderLimitError(providerID: "stormglass", providerName: "Stormglass", dailyLimit: 10, resetsAt: ForecastProviderLimitError.nextUTCMidnight(after: date))
    }

    func testSavedDataOnlyNeverCallsTheNetwork() async throws {
        let clock = Clock(start)
        let recorder = RequestRecorder()
        let usage = usage(clock: clock)
        let service = service(clock: clock, usage: usage, recorder: recorder)
        let bariloche = bariloche
        func saved() async throws -> SpotForecast? {
            try await ForecastCallPolicy.$usesOnlySavedLimitedData.withValue(true) {
                try await withThrowingTaskGroup(of: SpotForecast?.self) { group in
                    group.addTask { try await service.forecast(at: bariloche, modelIDs: ["stormglass"]) }
                    return try await group.next() ?? nil
                }
            }
        }
        do {
            _ = try await saved()
            XCTFail("expected noSavedForecast")
        } catch {
            XCTAssertEqual(error as? StormglassError, .noSavedForecast)
        }
        XCTAssertEqual(usage.callsToday, 0)

        _ = try await service.forecast(at: bariloche, modelIDs: ["stormglass"])
        clock.now = start.addingTimeInterval(8 * 3600)
        let reused = try await saved()
        XCTAssertEqual(reused?.forecast?.windSpeed(hh: "0"), 9.7)
        let calls = await recorder.requests.count
        XCTAssertEqual(calls, 1)
    }

    func testTheCacheSurvivesARestart() async throws {
        let folder = directory()
        let clock = Clock(start)
        let usage = usage(clock: clock)
        let first = RequestRecorder()
        _ = try await service(cache: StormglassCache(directory: folder), clock: clock, usage: usage, recorder: first).forecast(at: bariloche, modelIDs: [])
        let second = RequestRecorder()
        let spot = try await service(cache: StormglassCache(directory: folder), clock: clock, usage: usage, recorder: second).forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(spot?.forecast?.windSpeed(hh: "0"), 9.7)
        let count = await second.requests.count
        XCTAssertEqual(count, 0)
    }

    func testTheLastForecastIsUsedWhenTheDayIsUsedUp() async throws {
        let recorder = RequestRecorder()
        let clock = Clock(start)
        let counter = Counter()
        let service = service(clock: clock, recorder: recorder, status: { counter.next() == 1 ? 200 : 402 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        clock.now = start.addingTimeInterval(7 * 3600)
        let spot = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(spot?.forecast?.windSpeed(hh: "0"), 9.7)
        XCTAssertEqual(spot?.forecast?.retrievedAt, start)
        clock.now = start.addingTimeInterval(25 * 3600)
        let elsewhere = ForecastLocation(latitude: -38.0, longitude: -57.5, name: "Mar del Plata", country: "Argentina")
        await XCTAssertThrowsAsync(try await service.forecast(at: elsewhere, modelIDs: []), limit(at: clock.now))
    }

    func testQuotaExceededStopsTheNetworkForTheRestOfTheDay() async throws {
        let recorder = RequestRecorder()
        let clock = Clock(start)
        let service = service(clock: clock, recorder: recorder, status: { 402 })
        await XCTAssertThrowsAsync(try await service.forecast(at: bariloche, modelIDs: []), limit(at: start))
        await XCTAssertThrowsAsync(try await service.forecast(at: bariloche, modelIDs: []), limit(at: start))
        let count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(service.callsToday, 10)
    }

    func testTheServerCountAndQuotaWin() async throws {
        let recorder = RequestRecorder()
        let clock = Clock(start)
        let usage = usage(clock: clock)
        let body = #"{"hours":[{"time":"2026-12-17T00:00:00+00:00","windSpeed":{"sg":5}}],"meta":{"dailyQuota":500,"requestCount":42}}"#
        let service = service(clock: clock, usage: usage, recorder: recorder, body: { _ in Data(body.utf8) })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(service.callsToday, 42)
        XCTAssertEqual(service.dailyLimit, 500)
    }

    func testTheDailyLimitStopsTheNetworkUntilTheNextUTCDay() throws {
        let clock = Clock(start)
        let usage = usage(clock: clock)
        for _ in 0..<StormglassUsage.defaultDailyLimit {
            try usage.reserveCall(fingerprint: "a")
        }
        XCTAssertThrowsError(try usage.reserveCall(fingerprint: "a")) { XCTAssertEqual($0 as? StormglassError, .dailyLimitReached) }
        XCTAssertEqual(usage.callsToday, 10)
        clock.now = start.addingTimeInterval(24 * 3600)
        XCTAssertEqual(usage.callsToday, 0)
        XCTAssertNoThrow(try usage.reserveCall(fingerprint: "a"))
    }

    func testANewKeyStartsItsOwnCount() throws {
        let clock = Clock(start)
        let usage = usage(clock: clock)
        try usage.reserveCall(fingerprint: "a")
        usage.record(requestCount: 10, dailyQuota: 10, fingerprint: "a")
        XCTAssertThrowsError(try usage.reserveCall(fingerprint: "a"))
        XCTAssertNoThrow(try usage.reserveCall(fingerprint: "b"))
        XCTAssertEqual(usage.callsToday, 1)
        usage.record(requestCount: 3, dailyQuota: nil, fingerprint: "a")
        XCTAssertEqual(usage.callsToday, 1)
    }

    func testFingerprintNeverContainsTheKey() {
        let fingerprint = StormglassUsage.fingerprint("secret-key-123")
        XCTAssertEqual(fingerprint.count, 16)
        XCTAssertFalse(fingerprint.contains("secret"))
        XCTAssertEqual(fingerprint, StormglassUsage.fingerprint("secret-key-123"))
    }

    func testBrokenResponses() async throws {
        let recorder = RequestRecorder()
        await XCTAssertThrowsAsync(try await service(recorder: recorder, body: { _ in Data("not json".utf8) }).forecast(at: bariloche, modelIDs: []), StormglassError.invalidResponse)
        let empty = try await service(recorder: recorder, body: { _ in Data(#"{"hours":[],"meta":{}}"#.utf8) }).forecast(at: bariloche, modelIDs: [])
        XCTAssertNil(empty)
        let noWind = try await service(recorder: recorder, body: { _ in Data(#"{"hours":[{"time":"2026-12-17T00:00:00+00:00","airTemperature":{"sg":10}}]}"#.utf8) }).forecast(at: bariloche, modelIDs: [])
        XCTAssertNil(noWind)
    }

    func testInvalidCoordinatesAreRejected() {
        XCTAssertNil(StormglassForecastTranslator.forecastURL(latitude: 91, longitude: 0))
        XCTAssertNil(StormglassForecastTranslator.forecastURL(latitude: .nan, longitude: 0))
    }

    func testSearchIsLeftToOtherProviders() async {
        await XCTAssertThrowsAsync(try await StormglassForecastService(apiKey: { "k" }).searchPlaces("Bariloche"), StormglassError.searchUnavailable)
    }

    func testDescribesItsModel() {
        let service = StormglassForecastService(apiKey: { nil })
        XCTAssertEqual(service.providerName, "Stormglass")
        XCTAssertEqual(service.providerShortName, "SG")
        XCTAssertEqual(service.availableModels.map(\.id), ["stormglass"])
        XCTAssertEqual(service.defaultModelIDs, ["stormglass"])
        XCTAssertEqual(StormglassForecastService.providerID, "stormglass")
        XCTAssertEqual(StormglassForecastService.attributionURL.absoluteString, "https://stormglass.io")
        XCTAssertEqual(StormglassForecastService.apiKeyURL.absoluteString, "https://dashboard.stormglass.io/register")
    }

    func testItIsUsedOnlyWhenTurnedOnWithAKey() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "stormglass-registry-\(UUID().uuidString)"))
        let previousStore = ForecastProviderKeys.store
        ForecastProviderKeys.store = InMemoryForecastProviderKeyStore()
        ForecastProviderRegistry.removeAllProviders()
        ForecastProviderRegistry.register(StormglassForecastService.option)
        defer {
            ForecastProviderRegistry.removeAllProviders()
            ForecastProviderKeys.store = previousStore
        }
        let option = try XCTUnwrap(ForecastProviderRegistry.options.first)
        XCTAssertEqual(option.id, "stormglass")
        XCTAssertEqual(option.name, "Stormglass")
        XCTAssertTrue(option.requiresAPIKey)
        XCTAssertFalse(option.isMixable)
        XCTAssertEqual(option.apiKeyURL, StormglassForecastService.apiKeyURL)
        XCTAssertFalse(ForecastProviderRegistry.current(in: defaults) is StormglassForecastService)
        ForecastProviderRegistry.setEnabled("stormglass", true, in: defaults)
        XCTAssertFalse(ForecastProviderRegistry.current(in: defaults) is StormglassForecastService)
        ForecastProviderKeys.setAPIKey("test-key", for: "stormglass")
        XCTAssertTrue(ForecastProviderRegistry.current(in: defaults) is StormglassForecastService)
    }

    func testEveryModelHasASummaryInEveryLanguage() {
        for language in ["en", "es", "de", "fr", "pt"] {
            for model in StormglassModel.catalog {
                XCTAssertNotNil(StormglassModel.summaries[language]?[model.id], "\(language) \(model.id)")
            }
        }
        XCTAssertEqual(StormglassModel.summary(id: "stormglass", language: "ja"), StormglassModel.summary(id: "stormglass", language: "en"))
    }
}

final class Clock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

actor RequestRecorder {
    private(set) var requests = [URLRequest]()
    func append(_ request: URLRequest) {
        requests.append(request)
    }
}

func XCTAssertThrowsAsync<E: Error & Equatable>(_ expression: @autoclosure () async throws -> some Any, _ expected: E, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("Expected \(expected)", file: file, line: line)
    } catch let error as E {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("Unexpected \(error)", file: file, line: line)
    }
}
