package org.forescoop.ventus.stormglass

import com.google.gson.JsonParser
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import org.forescoop.ventus.data.provider.CombinedForecastProvider
import org.forescoop.ventus.data.provider.ForecastLocation
import org.forescoop.ventus.data.provider.ForecastProviderLimitException
import org.forescoop.ventus.data.provider.ForecastProviderUsage
import org.forescoop.ventus.data.provider.SavedLimitedDataOnly
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class StormglassClientTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val apiKey = "secret-key-123"
    private val start = 1_797_465_600_000L
    private val bariloche = ForecastLocation(-41.13, -71.31, "Bariloche", "Río Negro", "Argentina", "America/Argentina/Salta")
    private val marDelPlata = ForecastLocation(-38.0, -57.5, "Mar del Plata", null, "Argentina")
    private val quotaBody = """{"errors":{"key":"API Quota Exceeded"},"meta":{"dailyQuota":10,"requestCount":10}}"""

    class Clock(var now: Long)

    private inner class FakeClient(
        cache: StormglassCache = StormglassCache(),
        clock: Clock = Clock(start),
        usage: StormglassUsage = StormglassUsage(InMemoryStormglassUsageStore()) { clock.now },
        private val status: () -> Int = { 200 },
        private val body: (Int) -> String = { if (it == 200) FIXTURE else quotaBody }
    ) : StormglassClient(cache = cache, usage = usage, clock = { clock.now }, retryDelaysMillis = listOf(0)) {
        val sent = mutableListOf<HttpUrl>()
        val keys = mutableListOf<String>()

        override suspend fun send(url: HttpUrl, apiKey: String): StormglassResponse {
            sent.add(url)
            keys.add(apiKey)
            val code = status()
            return StormglassResponse(code, body(code))
        }
    }

    private fun provider(client: StormglassClient, key: String? = apiKey) =
        StormglassForecastProvider({ key }, StormglassRepository(client))

    private inline fun <reified T : Throwable> assertThrows(block: () -> Unit): T {
        try {
            block()
        } catch (e: Throwable) {
            if (e is T) return e
            fail("Unexpected $e")
        }
        fail("Expected ${T::class.simpleName}")
        throw AssertionError()
    }

    @Test
    fun forecastSendsTheKeyOnlyInTheHeader() = runBlocking {
        val client = FakeClient()
        val spot = provider(client).forecast(bariloche, listOf("stormglass"))
        assertEquals("Bariloche", spot.spotName)
        assertEquals("Argentina", spot.country)
        assertEquals(9.7, spot.forecasts.first().info!!.windSpeed("0")!!, 0.0)
        assertEquals(1.4, spot.forecasts.first().info!!.waveHeight("0")!!, 0.0)
        assertEquals(9.0, spot.forecasts.first().info!!.wavePeriod("0")!!, 0.0)
        val url = client.sent.single()
        assertEquals("https://api.stormglass.io/v2/weather/point", url.toString().substringBefore("?"))
        assertEquals("-41.130", url.queryParameter("lat"))
        assertEquals("-71.310", url.queryParameter("lng"))
        assertEquals("sg", url.queryParameter("source"))
        assertEquals(StormglassTranslator.PARAMS, url.queryParameter("params")!!.split(","))
        assertEquals(listOf(apiKey), client.keys)
        assertFalse(apiKey in url.toString())
    }

    @Test
    fun savedDataOnlyNeverCallsTheNetwork() = runBlocking {
        val clock = Clock(start)
        val client = FakeClient(clock = clock)
        val provider = CombinedForecastProvider(listOf(provider(client)))
        assertThrows<StormglassException> { withContext(SavedLimitedDataOnly) { provider.forecast(bariloche, listOf("stormglass")) } }
        assertEquals(0, client.sent.size)
        assertEquals(0, client.usage.callsToday)
        provider.forecast(bariloche, listOf("stormglass"))
        clock.now = start + 8 * 3600 * 1000L
        val reused = withContext(SavedLimitedDataOnly) { provider.forecast(bariloche, listOf("stormglass")) }
        assertEquals(9.7, reused.forecasts.first().info!!.windSpeed("0")!!, 0.0)
        assertEquals(1, client.sent.size)
    }

    @Test
    fun translatesWindWeatherAndWaves() {
        val json = StormglassTranslator.spotForecastJson(
            JsonParser.parseString(FIXTURE).asJsonObject, "1", "Bariloche", "Argentina", -41.13, -71.31, "America/Argentina/Salta"
        )!!
        val info = json.getAsJsonObject("forecast").getAsJsonObject("stormglass")
        fun value(type: String, hour: String): Double? = info.getAsJsonObject(type)?.get(hour)?.asDouble
        assertEquals(1_797_465_600L, info.get("initstamp").asLong)
        assertEquals(9.7, value("WINDSPD", "0")!!, 0.0)
        assertEquals(11.7, value("WINDSPD", "1")!!, 0.0)
        assertNull(value("WINDSPD", "2"))
        assertEquals(15.6, value("GUST", "0")!!, 0.0)
        assertEquals(17.5, value("GUST", "1")!!, 0.0)
        assertEquals(270.0, value("WINDDIR", "0")!!, 0.0)
        assertEquals("W", info.getAsJsonObject("WINDIRNAME").get("0").asString)
        assertEquals(11.0, value("TMP", "2")!!, 0.0)
        assertEquals(0.4, value("APCP1", "1")!!, 0.0)
        assertEquals(75.0, value("TCDC", "0")!!, 0.0)
        assertEquals(60.0, value("RH", "0")!!, 0.0)
        assertEquals(1012.3, value("SLP", "0")!!, 0.0)
        assertEquals(1.4, value("HTSGW", "0")!!, 0.0)
        assertEquals(9.0, value("PERPW", "0")!!, 0.0)
        assertEquals(250.0, value("DIRPW", "0")!!, 0.0)
        assertEquals(0.6, value("WVHGT", "0")!!, 0.0)
        assertEquals(4.0, value("WVPER", "0")!!, 0.0)
        assertEquals(265.0, value("WVDIR", "0")!!, 0.0)
        assertEquals(1.1, value("SWELLHGT", "0")!!, 0.0)
        assertEquals(12.0, value("SWELLPER", "0")!!, 0.0)
        assertEquals(240.0, value("SWELLDIR", "0")!!, 0.0)
        assertEquals(11.5, value("WTMP", "0")!!, 0.0)
        assertNull(value("HTSGW", "1"))
        assertEquals("America/Argentina/Salta", json.get("tz").asString)
        assertEquals(-3, json.get("gmt_hour_offset").asInt)
    }

    @Test
    fun missingKeyNeverCallsTheNetwork() {
        val client = FakeClient()
        assertThrows<StormglassMissingKeyException> { runBlocking { provider(client, "  ").forecast(bariloche, emptyList()) } }
        assertThrows<StormglassMissingKeyException> { runBlocking { provider(client, null).forecast(bariloche, emptyList()) } }
        assertTrue(client.sent.isEmpty())
    }

    @Test
    fun aRejectedKeyIsNotRetried() {
        val client = FakeClient(status = { 403 })
        val error = assertThrows<StormglassException> { runBlocking { provider(client).forecast(bariloche, emptyList()) } }
        assertEquals(403, error.statusCode)
        assertEquals(1, client.sent.size)
    }

    @Test
    fun serverErrorsAreRetriedOnce() = runBlocking {
        var calls = 0
        val client = FakeClient(status = { if (++calls == 1) 503 else 200 })
        assertNotNull(provider(client).forecast(bariloche, emptyList()))
        assertEquals(2, client.sent.size)
        val failing = FakeClient(status = { 500 })
        val error = assertThrows<StormglassException> { runBlocking { provider(failing).forecast(bariloche, emptyList()) } }
        assertEquals(500, error.statusCode)
        assertEquals(2, failing.sent.size)
    }

    @Test
    fun aFreshForecastIsReusedForAnHour() = runBlocking {
        val clock = Clock(start)
        val client = FakeClient(clock = clock)
        assertEquals(3_600_000L, StormglassCache.FRESH_LIFETIME_MILLIS)
        val first = provider(client).forecast(bariloche, emptyList())
        assertEquals(start / 1000, first.forecasts.first().info!!.retrievedAt)
        clock.now = start + StormglassCache.FRESH_LIFETIME_MILLIS - 1
        val cached = provider(client).forecast(bariloche, emptyList())
        assertEquals(start / 1000, cached.forecasts.first().info!!.retrievedAt)
        assertEquals(1, client.sent.size)
        clock.now = start + StormglassCache.FRESH_LIFETIME_MILLIS
        val refreshed = provider(client).forecast(bariloche, emptyList())
        assertEquals(clock.now / 1000, refreshed.forecasts.first().info!!.retrievedAt)
        assertEquals(2, client.sent.size)
    }

    @Test
    fun theCacheSurvivesARestart() = runBlocking {
        val directory = folder.newFolder("stormglass")
        val clock = Clock(start)
        val usage = StormglassUsage(InMemoryStormglassUsageStore()) { clock.now }
        provider(FakeClient(StormglassCache(directory), clock, usage)).forecast(bariloche, emptyList())
        val second = FakeClient(StormglassCache(directory), clock, usage)
        val spot = provider(second).forecast(bariloche, emptyList())
        assertEquals(9.7, spot.forecasts.first().info!!.windSpeed("0")!!, 0.0)
        assertTrue(second.sent.isEmpty())
    }

    @Test
    fun theLastForecastIsUsedWhenTheDayIsUsedUp() = runBlocking<Unit> {
        val clock = Clock(start)
        var calls = 0
        val client = FakeClient(clock = clock, status = { if (++calls == 1) 200 else 402 })
        provider(client).forecast(bariloche, emptyList())
        clock.now = start + 7 * 3600 * 1000L
        val spot = provider(client).forecast(bariloche, emptyList())
        assertEquals(9.7, spot.forecasts.first().info!!.windSpeed("0")!!, 0.0)
        val limit = assertThrows<ForecastProviderLimitException> { runBlocking { provider(client).forecast(marDelPlata, emptyList()) } }
        assertEquals("stormglass", limit.providerId)
        assertEquals(10, limit.dailyLimit)
        assertEquals(ForecastProviderLimitException.nextUtcMidnight(clock.now), limit.resetsAtMillis)
    }

    @Test
    fun quotaExceededStopsTheNetworkForTheRestOfTheDay() {
        val client = FakeClient(status = { 402 })
        val provider = provider(client)
        assertThrows<ForecastProviderLimitException> { runBlocking { provider.forecast(bariloche, emptyList()) } }
        assertThrows<ForecastProviderLimitException> { runBlocking { provider.forecast(bariloche, emptyList()) } }
        assertEquals(ForecastProviderUsage(10, 10), provider.usage)
        assertEquals(1, client.sent.size)
        assertEquals(10, provider.callsToday)
    }

    @Test
    fun theServerCountAndQuotaWin() = runBlocking {
        val body = """{"hours":[{"time":"2026-12-17T00:00:00+00:00","windSpeed":{"sg":5}}],"meta":{"dailyQuota":500,"requestCount":42}}"""
        val client = FakeClient(body = { body })
        val provider = provider(client)
        provider.forecast(bariloche, emptyList())
        assertEquals(42, provider.callsToday)
        assertEquals(500, provider.dailyLimit)
    }

    @Test
    fun theDailyLimitStopsTheNetworkUntilTheNextUtcDay() {
        val clock = Clock(start)
        val usage = StormglassUsage(InMemoryStormglassUsageStore()) { clock.now }
        repeat(StormglassUsage.DEFAULT_DAILY_LIMIT) { usage.reserveCall("a") }
        assertThrows<StormglassDailyLimitException> { usage.reserveCall("a") }
        assertEquals(10, usage.callsToday)
        clock.now = start + 24 * 3600 * 1000L
        assertEquals(0, usage.callsToday)
        usage.reserveCall("a")
    }

    @Test
    fun aNewKeyStartsItsOwnCount() {
        val usage = StormglassUsage(InMemoryStormglassUsageStore()) { start }
        usage.reserveCall("a")
        usage.record(10, 10, "a")
        assertThrows<StormglassDailyLimitException> { usage.reserveCall("a") }
        usage.reserveCall("b")
        assertEquals(1, usage.callsToday)
        usage.record(3, null, "a")
        assertEquals(1, usage.callsToday)
    }

    @Test
    fun fingerprintNeverContainsTheKey() {
        val fingerprint = StormglassUsage.fingerprint(apiKey)
        assertEquals(16, fingerprint.length)
        assertFalse("secret" in fingerprint)
        assertEquals(fingerprint, StormglassUsage.fingerprint(apiKey))
    }

    @Test
    fun brokenResponses() {
        assertThrows<StormglassException> { runBlocking { provider(FakeClient(body = { "not json" })).forecast(bariloche, emptyList()) } }
        assertThrows<StormglassException> { runBlocking { provider(FakeClient(body = { """{"hours":[],"meta":{}}""" })).forecast(bariloche, emptyList()) } }
        assertNull(StormglassTranslator.spotForecastJson(JsonParser.parseString("""{"hours":[{"time":"2026-12-17T00:00:00+00:00","airTemperature":{"sg":10}}]}""").asJsonObject))
    }

    @Test
    fun invalidCoordinatesAreRejected() {
        assertThrows<IllegalArgumentException> { StormglassTranslator.forecastUrl(91.0, 0.0) }
        assertThrows<IllegalArgumentException> { StormglassTranslator.forecastUrl(Double.NaN, 0.0) }
    }

    @Test
    fun describesItsModel() {
        val provider = StormglassForecastProvider({ null })
        assertEquals("stormglass", provider.id)
        assertEquals("Stormglass", provider.name)
        assertEquals("SG", provider.shortName)
        assertEquals(listOf("stormglass"), provider.models.map { it.id })
        assertEquals(listOf("stormglass"), provider.defaultModelIds)
        assertTrue(provider.requiresApiKey)
        assertFalse(provider.isMixable)
        assertEquals("https://dashboard.stormglass.io/register", provider.apiKeyUrl)
        assertEquals("https://stormglass.io", StormglassForecastProvider.ATTRIBUTION_URL)
    }

    @Test
    fun everyModelHasASummaryInEveryLanguage() {
        for (language in listOf("en", "es", "de", "fr", "pt")) {
            for (model in StormglassModel.catalog) {
                assertNotNull("$language ${model.id}", StormglassModel.summaries[language]?.get(model.id))
            }
        }
        assertEquals(StormglassModel.summary("stormglass", "en"), StormglassModel.summary("stormglass", "ja"))
    }

    companion object {
        val FIXTURE = """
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
        """.trimIndent()
    }
}
