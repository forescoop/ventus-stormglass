package org.forescoop.ventus.stormglass

import com.google.gson.Gson
import com.google.gson.GsonBuilder
import com.google.gson.JsonObject
import org.forescoop.ventus.data.location.ForecastLocations
import org.forescoop.ventus.data.model.Forecast
import org.forescoop.ventus.data.model.ForecastDeserializer
import org.forescoop.ventus.data.model.SpotForecast
import org.forescoop.ventus.data.model.SpotForecastDeserializer
import org.forescoop.ventus.data.model.TimeWeather
import org.forescoop.ventus.data.model.TimeWeatherDeserializer

class StormglassRepository(private val client: StormglassClient = StormglassClient()) {

    val usage: StormglassUsage get() = client.usage

    suspend fun forecast(
        apiKey: String?,
        latitude: Double,
        longitude: Double,
        name: String? = null,
        country: String? = null,
        spotId: String? = null,
        timeZone: String? = null
    ): SpotForecast {
        val key = apiKey?.trim()?.takeIf { it.isNotEmpty() } ?: throw StormglassMissingKeyException()
        val (response, fetchedAt) = client.timedForecast(latitude, longitude, key)
        val json = StormglassTranslator.spotForecastJson(
            response,
            spotId ?: ForecastLocations.coordinateId(latitude, longitude),
            name?.takeIf { it.isNotEmpty() },
            country,
            latitude,
            longitude,
            timeZone
        ) ?: throw StormglassException(null, "No forecast data for this location")
        json.getAsJsonObject("forecast")?.entrySet()?.forEach { (_, info) ->
            if (info.isJsonObject) info.asJsonObject.addProperty("retrieved_at", fetchedAt / 1000)
        }
        return spotForecast(json)
    }

    companion object {
        val gson: Gson = GsonBuilder()
            .registerTypeAdapter(TimeWeather::class.java, TimeWeatherDeserializer())
            .registerTypeAdapter(Forecast::class.java, ForecastDeserializer())
            .registerTypeAdapter(SpotForecast::class.java, SpotForecastDeserializer())
            .create()

        fun spotForecast(json: JsonObject): SpotForecast = gson.fromJson(json, SpotForecast::class.java)
    }
}
