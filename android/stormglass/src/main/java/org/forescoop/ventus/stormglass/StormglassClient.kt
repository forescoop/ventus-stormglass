package org.forescoop.ventus.stormglass

import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import org.forescoop.ventus.data.provider.ForecastProviderLimitException
import org.forescoop.ventus.data.provider.SavedLimitedDataOnlyKey
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

open class StormglassException(val statusCode: Int?, message: String) : IOException(message)

class StormglassMissingKeyException : StormglassException(null, "No Stormglass API key")

data class StormglassResponse(val code: Int, val body: String)

class StormglassCache(private val directory: File? = null) {
    data class Entry(val savedMillis: Long, val body: String)

    private val entries = ConcurrentHashMap<String, Entry>()

    fun forecast(url: String, now: Long): String? = fresh(url, now)?.body

    fun stale(url: String, now: Long): String? = staleEntry(url, now)?.body

    fun fresh(url: String, now: Long): Entry? =
        entry(url)?.takeIf { it.savedMillis <= now && now - it.savedMillis < FRESH_LIFETIME_MILLIS }

    fun staleEntry(url: String, now: Long): Entry? =
        entry(url)?.takeIf { now - it.savedMillis < STALE_LIFETIME_MILLIS }

    fun store(url: String, body: String, now: Long) {
        entries.entries.removeIf { now - it.value.savedMillis >= STALE_LIFETIME_MILLIS }
        entries[url] = Entry(now, body)
        val file = file(url) ?: return
        runCatching {
            file.parentFile?.mkdirs()
            val temporary = File(file.parentFile, "${file.name}.tmp")
            temporary.writeText("$now\n$body")
            if (!temporary.renameTo(file)) {
                file.delete()
                temporary.renameTo(file)
            }
        }
    }

    fun clear() {
        entries.clear()
        directory?.deleteRecursively()
    }

    private fun entry(url: String): Entry? {
        entries[url]?.let { return it }
        val text = file(url)?.takeIf { it.exists() }?.let { runCatching { it.readText() }.getOrNull() } ?: return null
        val separator = text.indexOf('\n').takeIf { it > 0 } ?: return null
        val saved = text.substring(0, separator).toLongOrNull() ?: return null
        return Entry(saved, text.substring(separator + 1)).also { entries[url] = it }
    }

    private fun file(url: String): File? {
        val directory = directory ?: return null
        val name = MessageDigest.getInstance("SHA-256").digest(url.toByteArray()).joinToString("") { "%02x".format(it) }
        return File(directory, "$name.json")
    }

    companion object {
        const val FRESH_LIFETIME_MILLIS = 3600 * 1000L
        const val STALE_LIFETIME_MILLIS = 24 * 3600 * 1000L
    }
}

open class StormglassClient(
    private val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .build(),
    private val cache: StormglassCache = StormglassCache(),
    val usage: StormglassUsage = StormglassUsage(),
    private val clock: () -> Long = System::currentTimeMillis,
    private val retryDelaysMillis: List<Long> = listOf(2_000)
) {
    suspend fun forecast(latitude: Double, longitude: Double, apiKey: String): JsonObject =
        timedForecast(latitude, longitude, apiKey).first

    suspend fun timedForecast(latitude: Double, longitude: Double, apiKey: String): Pair<JsonObject, Long> {
        val url = StormglassTranslator.forecastUrl(latitude, longitude)
        val key = url.toString()
        cache.fresh(key, clock())?.let { return parseObject(it.body) to it.savedMillis }
        if (currentCoroutineContext()[SavedLimitedDataOnlyKey] != null) {
            val saved = cache.staleEntry(key, clock()) ?: throw StormglassException(null, "No saved Stormglass forecast")
            return parseObject(saved.body) to saved.savedMillis
        }
        val body = try {
            fetch(url, apiKey).body.also { parseObject(it) }
        } catch (e: IOException) {
            val stale = cache.staleEntry(key, clock())
            if (stale != null && canUseStale(e)) return parseObject(stale.body) to stale.savedMillis
            if (e is StormglassDailyLimitException) {
                throw ForecastProviderLimitException(
                    StormglassForecastProvider.ID, "Stormglass", usage.dailyLimit,
                    ForecastProviderLimitException.nextUtcMidnight(clock())
                )
            }
            throw e
        }
        val fetchedAt = clock()
        cache.store(key, body, fetchedAt)
        return parseObject(body) to fetchedAt
    }

    suspend fun fetch(url: HttpUrl, apiKey: String): StormglassResponse {
        val fingerprint = StormglassUsage.fingerprint(apiKey)
        usage.reserveCall(fingerprint)
        return retrying {
            val response = send(url, apiKey)
            val (requestCount, dailyQuota) = meta(response.body)
            usage.record(requestCount, dailyQuota, fingerprint)
            if (response.code == 402 || response.code == 429) {
                usage.recordExhausted(fingerprint)
                throw StormglassDailyLimitException()
            }
            if (response.code !in 200..299) throw StormglassException(response.code, message(response.code))
            response
        }
    }

    private suspend fun retrying(operation: suspend () -> StormglassResponse): StormglassResponse {
        var attempt = 0
        while (true) {
            try {
                return operation()
            } catch (e: StormglassDailyLimitException) {
                throw e
            } catch (e: StormglassException) {
                if (!isRetryable(e.statusCode) || attempt >= retryDelaysMillis.size) throw e
            } catch (e: InterruptedIOException) {
                if (attempt >= retryDelaysMillis.size) throw e
            }
            delay(retryDelaysMillis[attempt++])
        }
    }

    protected open suspend fun send(url: HttpUrl, apiKey: String): StormglassResponse = withContext(Dispatchers.IO) {
        val request = Request.Builder().url(url)
            .header("Authorization", apiKey)
            .header("Accept", "application/json")
            .build()
        http.newCall(request).execute().use { response ->
            StormglassResponse(response.code, response.body?.string().orEmpty())
        }
    }

    companion object {
        fun isRetryable(statusCode: Int?): Boolean = statusCode in 500..599

        fun canUseStale(error: IOException): Boolean = when (error) {
            is StormglassMissingKeyException -> false
            is StormglassDailyLimitException -> true
            is StormglassException -> error.statusCode == null || error.statusCode !in setOf(401, 403)
            else -> true
        }

        fun message(statusCode: Int): String = when (statusCode) {
            401, 403 -> "Stormglass rejected the API key"
            else -> "HTTP $statusCode"
        }

        fun meta(body: String): Pair<Int?, Int?> {
            val meta = runCatching { JsonParser.parseString(body) }.getOrNull()
                ?.takeIf { it.isJsonObject }?.asJsonObject?.get("meta")?.takeIf { it.isJsonObject }?.asJsonObject
                ?: return null to null
            fun int(name: String): Int? = meta.get(name)?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt
            return int("requestCount") to int("dailyQuota")
        }

        fun parseObject(body: String): JsonObject {
            val element: JsonElement = runCatching { JsonParser.parseString(body) }.getOrNull()
                ?: throw StormglassException(null, "Invalid response")
            if (!element.isJsonObject) throw StormglassException(null, "Invalid response")
            return element.asJsonObject
        }
    }
}
