package org.forescoop.ventus.stormglass

import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonPrimitive
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.forescoop.ventus.data.model.TypeOfWeather
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Locale
import kotlin.math.acos
import kotlin.math.asin
import kotlin.math.atan
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.tan

object StormglassTranslator {
    const val BASE_URL = "https://api.stormglass.io/v2"
    const val SOURCE = "sg"
    const val METERS_PER_SECOND_TO_KNOTS = 3600.0 / 1852.0
    const val MISSING_VALUE = -999.0

    val PARAMS = listOf(
        "windSpeed", "gust", "windDirection", "airTemperature", "precipitation", "cloudCover", "humidity", "pressure",
        "waveHeight", "wavePeriod", "waveDirection", "windWaveHeight", "windWavePeriod", "windWaveDirection",
        "swellHeight", "swellPeriod", "swellDirection", "waterTemperature",
    )

    private val compass = listOf("N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW")

    private fun coordinate(value: Double) = String.format(Locale.US, "%.3f", value)

    fun forecastUrl(latitude: Double, longitude: Double): HttpUrl {
        require(latitude.isFinite() && longitude.isFinite() && latitude in -90.0..90.0 && longitude in -180.0..180.0) { "Invalid coordinate" }
        return BASE_URL.toHttpUrl().newBuilder()
            .addPathSegment("weather")
            .addPathSegment("point")
            .addQueryParameter("lat", coordinate(latitude))
            .addQueryParameter("lng", coordinate(longitude))
            .addQueryParameter("params", PARAMS.joinToString(","))
            .addQueryParameter("source", SOURCE)
            .build()
    }

    fun spotForecastJson(
        response: JsonObject,
        spotId: String = "0",
        name: String? = null,
        country: String? = null,
        latitude: Double? = null,
        longitude: Double? = null,
        timeZone: String? = null,
    ): JsonObject? {
        val hours = response.get("hours")?.takeIf { it.isJsonArray }?.asJsonArray ?: JsonArray()
        val steps = hours.mapNotNull { element ->
            val item = element.takeIf { it.isJsonObject }?.asJsonObject ?: return@mapNotNull null
            val time = item.string("time")?.let(::timestamp) ?: return@mapNotNull null
            time to item
        }.sortedBy { it.first }
        val start = steps.firstOrNull()?.first ?: return null
        val model = StormglassModel.catalog.first()
        val fields = linkedMapOf<String, JsonObject>()
        fun set(type: TypeOfWeather, hour: Long, value: JsonPrimitive) {
            fields.getOrPut(type.name) { JsonObject() }.add(hour.toString(), value)
        }
        for ((time, item) in steps) {
            val hour = (time - start) / 3600
            if (hour < 0) continue
            value(item, "windSpeed")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.WINDSPD, hour, JsonPrimitive(knots(it))) }
            value(item, "gust")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.GUST, hour, JsonPrimitive(knots(it))) }
            value(item, "windDirection")?.let {
                set(TypeOfWeather.WINDDIR, hour, JsonPrimitive(it))
                set(TypeOfWeather.WINDIRNAME, hour, JsonPrimitive(directionName(it)))
            }
            value(item, "airTemperature")?.let {
                set(TypeOfWeather.TMP, hour, JsonPrimitive(it))
                set(TypeOfWeather.TMPE, hour, JsonPrimitive(it))
            }
            value(item, "cloudCover")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.TCDC, hour, JsonPrimitive(it.roundToInt())) }
            value(item, "humidity")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.RH, hour, JsonPrimitive(it.roundToInt())) }
            value(item, "pressure")?.takeIf { it > 0 }?.let { set(TypeOfWeather.SLP, hour, JsonPrimitive(it)) }
            value(item, "precipitation")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.APCP1, hour + 1, JsonPrimitive(it)) }
            value(item, "waveHeight")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.HTSGW, hour, JsonPrimitive(it)) }
            value(item, "wavePeriod")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.PERPW, hour, JsonPrimitive(it)) }
            value(item, "waveDirection")?.let { set(TypeOfWeather.DIRPW, hour, JsonPrimitive(it)) }
            value(item, "windWaveHeight")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.WVHGT, hour, JsonPrimitive(it)) }
            value(item, "windWavePeriod")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.WVPER, hour, JsonPrimitive(it)) }
            value(item, "windWaveDirection")?.let { set(TypeOfWeather.WVDIR, hour, JsonPrimitive(it)) }
            value(item, "swellHeight")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.SWELLHGT, hour, JsonPrimitive(it)) }
            value(item, "swellPeriod")?.takeIf { it >= 0 }?.let { set(TypeOfWeather.SWELLPER, hour, JsonPrimitive(it)) }
            value(item, "swellDirection")?.let { set(TypeOfWeather.SWELLDIR, hour, JsonPrimitive(it)) }
            value(item, "waterTemperature")?.let { set(TypeOfWeather.WTMP, hour, JsonPrimitive(it)) }
        }
        val wind = fields[TypeOfWeather.WINDSPD.name]
        if (wind == null || wind.size() == 0) return null
        val info = JsonObject().apply {
            addProperty("initstamp", start)
            addProperty("model_name", model.name)
            fields.forEach { (key, value) -> add(key, value) }
        }
        val meta = response.obj("meta")
        val lat = latitude ?: measured(meta?.get("lat")) ?: 0.0
        val lon = longitude ?: measured(meta?.get("lng")) ?: 0.0
        val zone = timeZone?.let { runCatching { ZoneId.of(it) }.getOrNull() }
        val startInstant = Instant.ofEpochSecond(start)
        val offsetSeconds = zone?.rules?.getOffset(startInstant)?.totalSeconds ?: ((lon / 15).roundToInt() * 3600)
        return JsonObject().apply {
            addProperty("id_spot", spotId)
            addProperty("spotname", name.orEmpty())
            addProperty("country", country.orEmpty())
            addProperty("lat", lat)
            addProperty("lon", lon)
            addProperty("alt", 0)
            addProperty("gmt_hour_offset", offsetSeconds / 3600)
            add("models", JsonArray())
            add("forecast", JsonObject().apply { add(model.id, info) })
            if (zone != null) addProperty("tz", timeZone)
            sunTime(true, startInstant, lat, lon, offsetSeconds)?.let { addProperty("sunrise", it) }
            sunTime(false, startInstant, lat, lon, offsetSeconds)?.let { addProperty("sunset", it) }
        }
    }

    internal fun value(item: JsonObject, name: String): Double? {
        val sources = item.obj(name) ?: return null
        measured(sources.get(SOURCE))?.let { return it }
        return sources.keySet().sorted().firstNotNullOfOrNull { measured(sources.get(it)) }
    }

    internal fun timestamp(text: String): Long? = runCatching { java.time.OffsetDateTime.parse(text).toEpochSecond() }.getOrNull()

    internal fun measured(value: JsonElement?): Double? = number(value)?.takeIf { it != MISSING_VALUE }

    internal fun knots(metersPerSecond: Double): Double = (metersPerSecond * METERS_PER_SECOND_TO_KNOTS * 10).roundToLong() / 10.0

    internal fun sunTime(rising: Boolean, instant: Instant, latitude: Double, longitude: Double, offsetSeconds: Int): String? {
        val day = instant.atOffset(ZoneOffset.ofTotalSeconds(offsetSeconds)).dayOfYear
        val radians = Math.PI / 180
        val longitudeHour = longitude / 15
        val t = day + ((if (rising) 6 else 18) - longitudeHour) / 24
        val anomaly = 0.9856 * t - 3.289
        var trueLongitude = anomaly + 1.916 * sin(anomaly * radians) + 0.020 * sin(2 * anomaly * radians) + 282.634
        trueLongitude = ((trueLongitude % 360) + 360) % 360
        var ascension = atan(0.91764 * tan(trueLongitude * radians)) / radians
        ascension = ((ascension % 360) + 360) % 360
        ascension += (floor(trueLongitude / 90) - floor(ascension / 90)) * 90
        ascension /= 15
        val sinDeclination = 0.39782 * sin(trueLongitude * radians)
        val cosDeclination = cos(asin(sinDeclination))
        val cosHour = (cos(90.833 * radians) - sinDeclination * sin(latitude * radians)) / (cosDeclination * cos(latitude * radians))
        if (cosHour < -1 || cosHour > 1) return null
        val hourAngle = (if (rising) 360 - acos(cosHour) / radians else acos(cosHour) / radians) / 15
        val local = hourAngle + ascension - 0.06571 * t - 6.622
        val universal = local - longitudeHour
        val minutes = Math.round(universal * 60 + offsetSeconds / 60.0).toInt()
        val wrapped = ((minutes % 1440) + 1440) % 1440
        return String.format(Locale.US, "%02d:%02d", wrapped / 60, wrapped % 60)
    }

    fun directionName(degrees: Double): String {
        val normalized = ((degrees % 360) + 360) % 360
        return compass[(normalized / 22.5).roundToInt() % compass.size]
    }

    fun number(value: JsonElement?): Double? {
        if (value == null || !value.isJsonPrimitive || !value.asJsonPrimitive.isNumber) return null
        return value.asDouble.takeIf { it.isFinite() }
    }

    private fun JsonObject.obj(key: String): JsonObject? = get(key)?.takeIf { it.isJsonObject }?.asJsonObject
    private fun JsonObject.string(key: String): String? = get(key)?.takeIf { it.isJsonPrimitive }?.asString
}
