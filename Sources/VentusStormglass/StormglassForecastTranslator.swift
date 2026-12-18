import Foundation
import Ventus

public enum StormglassForecastTranslator {
    public static let baseURL = "https://api.stormglass.io/v2"
    public static let source = "sg"
    public static let metersPerSecondToKnots = 3600.0 / 1852.0
    public static let missingValue = -999.0
    public static let params = [
        "windSpeed", "gust", "windDirection", "airTemperature", "precipitation", "cloudCover", "humidity", "pressure",
        "waveHeight", "wavePeriod", "waveDirection", "windWaveHeight", "windWavePeriod", "windWaveDirection",
        "swellHeight", "swellPeriod", "swellDirection", "waterTemperature",
    ]

    public static func forecastURL(latitude: Double, longitude: Double) -> URL? {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        var components = URLComponents(string: "\(baseURL)/weather/point")
        components?.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.3f", latitude)),
            URLQueryItem(name: "lng", value: String(format: "%.3f", longitude)),
            URLQueryItem(name: "params", value: params.joined(separator: ",")),
            URLQueryItem(name: "source", value: source),
        ]
        return components?.url
    }

    public static func spotForecastMap(
        response: [String: Any],
        spotID: String = "0",
        name: String? = nil,
        country: String? = nil,
        coordinate: (latitude: Double, longitude: Double)? = nil,
        timeZone identifier: String? = nil
    ) -> [String: Any]? {
        let hours = (response["hours"] as? [[String: Any]]) ?? []
        let steps = hours.compactMap { item -> (Int, [String: Any])? in
            guard let time = (item["time"] as? String).flatMap(timestamp) else { return nil }
            return (time, item)
        }.sorted { $0.0 < $1.0 }
        guard let start = steps.first?.0, let model = StormglassModel.catalog.first else { return nil }
        var fields = [String: [String: Any]]()
        func set(_ type: TypeOfWeather, _ hour: Int, _ value: Any) {
            fields[type.rawValue, default: [:]][String(hour)] = value
        }
        for (time, item) in steps {
            let hour = (time - start) / 3600
            guard hour >= 0 else { continue }
            if let speed = value(item, "windSpeed"), speed >= 0 { set(.WINDSPD, hour, NSNumber(value: knots(speed))) }
            if let gust = value(item, "gust"), gust >= 0 { set(.GUST, hour, NSNumber(value: knots(gust))) }
            if let degrees = value(item, "windDirection") {
                set(.WINDDIR, hour, NSNumber(value: degrees))
                set(.WINDIRNAME, hour, directionName(degrees))
            }
            if let temperature = value(item, "airTemperature") {
                set(.TMP, hour, NSNumber(value: temperature))
                set(.TMPE, hour, NSNumber(value: temperature))
            }
            if let cloud = value(item, "cloudCover"), cloud >= 0 { set(.TCDC, hour, NSNumber(value: Int(cloud.rounded()))) }
            if let humidity = value(item, "humidity"), humidity >= 0 { set(.RH, hour, NSNumber(value: Int(humidity.rounded()))) }
            if let pressure = value(item, "pressure"), pressure > 0 { set(.SLP, hour, NSNumber(value: pressure)) }
            if let precipitation = value(item, "precipitation"), precipitation >= 0 { set(.APCP1, hour + 1, NSNumber(value: precipitation)) }
            if let height = value(item, "waveHeight"), height >= 0 { set(.HTSGW, hour, NSNumber(value: height)) }
            if let period = value(item, "wavePeriod"), period >= 0 { set(.PERPW, hour, NSNumber(value: period)) }
            if let direction = value(item, "waveDirection") { set(.DIRPW, hour, NSNumber(value: direction)) }
            if let height = value(item, "windWaveHeight"), height >= 0 { set(.WVHGT, hour, NSNumber(value: height)) }
            if let period = value(item, "windWavePeriod"), period >= 0 { set(.WVPER, hour, NSNumber(value: period)) }
            if let direction = value(item, "windWaveDirection") { set(.WVDIR, hour, NSNumber(value: direction)) }
            if let height = value(item, "swellHeight"), height >= 0 { set(.SWELLHGT, hour, NSNumber(value: height)) }
            if let period = value(item, "swellPeriod"), period >= 0 { set(.SWELLPER, hour, NSNumber(value: period)) }
            if let direction = value(item, "swellDirection") { set(.SWELLDIR, hour, NSNumber(value: direction)) }
            if let water = value(item, "waterTemperature") { set(.WTMP, hour, NSNumber(value: water)) }
        }
        guard let wind = fields[TypeOfWeather.WINDSPD.rawValue], !wind.isEmpty else { return nil }
        var info: [String: Any] = ["initstamp": start, "model_name": model.name]
        for (key, value) in fields { info[key] = value }
        let meta = response["meta"] as? [String: Any]
        let latitude = coordinate?.latitude ?? meta.flatMap { measured($0["lat"]) } ?? 0
        let longitude = coordinate?.longitude ?? meta.flatMap { measured($0["lng"]) } ?? 0
        let zone = identifier.flatMap(TimeZone.init(identifier:))
        let startDate = Date(timeIntervalSince1970: TimeInterval(start))
        let offsetSeconds = zone?.secondsFromGMT(for: startDate) ?? Int((longitude / 15).rounded()) * 3600
        var map: [String: Any] = [
            "id_spot": spotID,
            "spotname": name ?? "",
            "country": country ?? "",
            "lat": latitude,
            "lon": longitude,
            "alt": 0,
            "gmt_hour_offset": offsetSeconds / 3600,
            "models": [Int](),
            "forecast": [model.id: info],
        ]
        if zone != nil, let identifier { map["tz"] = identifier }
        if let sunrise = sunTime(rising: true, on: startDate, latitude: latitude, longitude: longitude, offsetSeconds: offsetSeconds) { map["sunrise"] = sunrise }
        if let sunset = sunTime(rising: false, on: startDate, latitude: latitude, longitude: longitude, offsetSeconds: offsetSeconds) { map["sunset"] = sunset }
        return map
    }

    static func value(_ item: [String: Any], _ name: String) -> Double? {
        guard let sources = item[name] as? [String: Any] else { return nil }
        if let preferred = measured(sources[source]) { return preferred }
        return sources.keys.sorted().lazy.compactMap { measured(sources[$0]) }.first
    }

    static func timestamp(_ text: String) -> Int? {
        guard let date = try? Date(text, strategy: .iso8601) else { return nil }
        return Int(date.timeIntervalSince1970)
    }

    static func measured(_ value: Any?) -> Double? {
        guard let value, let number = number(value), number != missingValue else { return nil }
        return number
    }

    static func knots(_ metersPerSecond: Double) -> Double {
        (metersPerSecond * metersPerSecondToKnots * 10).rounded() / 10
    }

    static func sunTime(rising: Bool, on date: Date, latitude: Double, longitude: Double, offsetSeconds: Int) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetSeconds) ?? .gmt
        guard let day = calendar.ordinality(of: .day, in: .year, for: date) else { return nil }
        let radians = Double.pi / 180
        let longitudeHour = longitude / 15
        let t = Double(day) + ((rising ? 6 : 18) - longitudeHour) / 24
        let anomaly = 0.9856 * t - 3.289
        var trueLongitude = anomaly + 1.916 * sin(anomaly * radians) + 0.020 * sin(2 * anomaly * radians) + 282.634
        trueLongitude = (trueLongitude.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        var ascension = atan(0.91764 * tan(trueLongitude * radians)) / radians
        ascension = (ascension.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        ascension += (floor(trueLongitude / 90) - floor(ascension / 90)) * 90
        ascension /= 15
        let sinDeclination = 0.39782 * sin(trueLongitude * radians)
        let cosDeclination = cos(asin(sinDeclination))
        let cosHour = (cos(90.833 * radians) - sinDeclination * sin(latitude * radians)) / (cosDeclination * cos(latitude * radians))
        guard (-1...1).contains(cosHour) else { return nil }
        let hourAngle = (rising ? 360 - acos(cosHour) / radians : acos(cosHour) / radians) / 15
        let local = hourAngle + ascension - 0.06571 * t - 6.622
        let universal = local - longitudeHour
        let minutes = Int((universal * 60 + Double(offsetSeconds) / 60).rounded())
        let wrapped = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", wrapped / 60, wrapped % 60)
    }

    static func directionName(_ degrees: Double) -> String {
        let compass = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        let normalized = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return compass[Int((normalized / 22.5).rounded()) % compass.count]
    }

    static func number(_ value: Any) -> Double? {
        switch value {
        case let value as Double: value.isFinite ? value : nil
        case let value as Int: Double(value)
        case let value as NSNumber: value.doubleValue.isFinite ? value.doubleValue : nil
        default: nil
        }
    }
}
