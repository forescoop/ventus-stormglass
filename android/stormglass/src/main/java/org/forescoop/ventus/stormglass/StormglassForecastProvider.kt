package org.forescoop.ventus.stormglass

import android.content.Context
import org.forescoop.ventus.data.model.SpotForecast
import org.forescoop.ventus.data.provider.ForecastLocation
import org.forescoop.ventus.data.provider.ForecastModelInfo
import org.forescoop.ventus.data.provider.ForecastProvider
import org.forescoop.ventus.data.provider.ForecastProviderUsage
import org.forescoop.ventus.data.provider.ProviderApiKeys
import java.io.File

class StormglassForecastProvider(
    private val apiKey: () -> String? = { ProviderApiKeys.apiKey(ID) },
    private val repository: StormglassRepository = StormglassRepository()
) : ForecastProvider {
    override val id = ID
    override val name = "Stormglass"
    override val shortName = "SG"
    override val models = StormglassModel.catalog.map { ForecastModelInfo(it.id, it.name, it.provider, it.summary) }
    override val defaultModelIds = StormglassModel.defaultModels
    override val requiresApiKey = true
    override val isMixable = false
    override val apiKeyUrl = API_KEY_URL
    override val usage: ForecastProviderUsage get() = ForecastProviderUsage(callsToday, dailyLimit)

    override suspend fun forecast(location: ForecastLocation, modelIds: List<String>): SpotForecast =
        repository.forecast(apiKey(), location.latitude, location.longitude, location.name, location.country, location.spotId, location.timeZone)

    override suspend fun searchPlaces(query: String, languageCode: String): List<ForecastLocation> =
        throw StormglassException(null, "Stormglass place search is not used")

    val callsToday: Int get() = repository.usage.callsToday
    val dailyLimit: Int get() = repository.usage.dailyLimit

    companion object {
        const val ID = "stormglass"
        const val ATTRIBUTION = "Data from Stormglass"
        const val ATTRIBUTION_URL = "https://stormglass.io"
        const val API_KEY_URL = "https://dashboard.stormglass.io/register"

        fun create(context: Context, apiKey: () -> String? = { ProviderApiKeys.apiKey(ID) }): StormglassForecastProvider =
            StormglassForecastProvider(
                apiKey,
                StormglassRepository(
                    StormglassClient(
                        cache = StormglassCache(File(context.cacheDir, "stormglass")),
                        usage = StormglassUsage(SharedPreferencesStormglassUsageStore.from(context))
                    )
                )
            )
    }
}
