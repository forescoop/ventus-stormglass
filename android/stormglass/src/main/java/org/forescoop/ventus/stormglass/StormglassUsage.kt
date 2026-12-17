package org.forescoop.ventus.stormglass

import android.content.Context
import android.content.SharedPreferences
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneOffset
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

class StormglassDailyLimitException : StormglassException(null, "Stormglass daily call budget reached")

interface StormglassUsageStore {
    fun getString(key: String): String?
    fun getInt(key: String): Int?
    fun putString(key: String, value: String)
    fun putInt(key: String, value: Int)
    fun remove(key: String)
}

class InMemoryStormglassUsageStore : StormglassUsageStore {
    private val values = ConcurrentHashMap<String, Any>()

    override fun getString(key: String): String? = values[key] as? String
    override fun getInt(key: String): Int? = values[key] as? Int
    override fun putString(key: String, value: String) {
        values[key] = value
    }
    override fun putInt(key: String, value: Int) {
        values[key] = value
    }
    override fun remove(key: String) {
        values.remove(key)
    }

    fun entries(): Map<String, Any> = values.toMap()
}

class SharedPreferencesStormglassUsageStore(private val preferences: SharedPreferences) : StormglassUsageStore {
    override fun getString(key: String): String? = preferences.getString(key, null)
    override fun getInt(key: String): Int? = if (preferences.contains(key)) preferences.getInt(key, 0) else null
    override fun putString(key: String, value: String) {
        preferences.edit().putString(key, value).apply()
    }
    override fun putInt(key: String, value: Int) {
        preferences.edit().putInt(key, value).apply()
    }
    override fun remove(key: String) {
        preferences.edit().remove(key).apply()
    }

    companion object {
        const val PREFERENCES_NAME = "stormglass"

        fun from(context: Context): SharedPreferencesStormglassUsageStore =
            SharedPreferencesStormglassUsageStore(context.getSharedPreferences(PREFERENCES_NAME, Context.MODE_PRIVATE))
    }
}

class StormglassUsage(
    private val store: StormglassUsageStore = InMemoryStormglassUsageStore(),
    private val clock: () -> Long = System::currentTimeMillis
) {
    val dailyLimit: Int
        @Synchronized get() = store.getInt(QUOTA_KEY) ?: DEFAULT_DAILY_LIMIT

    val callsToday: Int
        @Synchronized get() = used(day(clock()))

    @Synchronized
    fun reserveCall(fingerprint: String) {
        val day = day(clock())
        if (store.getString(FINGERPRINT_KEY) != fingerprint) {
            store.putString(FINGERPRINT_KEY, fingerprint)
            store.remove(QUOTA_KEY)
            store.remove(SERVER_COUNT_KEY)
            store.putInt(CALLS_KEY, 0)
        }
        if (store.getString(DAY_KEY) != day) {
            store.putString(DAY_KEY, day)
            store.putInt(CALLS_KEY, 0)
        }
        if (used(day) >= (store.getInt(QUOTA_KEY) ?: DEFAULT_DAILY_LIMIT)) throw StormglassDailyLimitException()
        store.putInt(CALLS_KEY, (store.getInt(CALLS_KEY) ?: 0) + 1)
    }

    @Synchronized
    fun record(requestCount: Int?, dailyQuota: Int?, fingerprint: String) {
        if (store.getString(FINGERPRINT_KEY) != fingerprint) return
        if (dailyQuota != null && dailyQuota > 0) store.putInt(QUOTA_KEY, dailyQuota)
        if (requestCount != null && requestCount >= 0) {
            store.putInt(SERVER_COUNT_KEY, requestCount)
            store.putString(SERVER_DAY_KEY, day(clock()))
        }
    }

    @Synchronized
    fun recordExhausted(fingerprint: String) {
        if (store.getString(FINGERPRINT_KEY) != fingerprint) return
        store.putInt(SERVER_COUNT_KEY, store.getInt(QUOTA_KEY) ?: DEFAULT_DAILY_LIMIT)
        store.putString(SERVER_DAY_KEY, day(clock()))
    }

    private fun used(day: String): Int {
        val local = if (store.getString(DAY_KEY) == day) store.getInt(CALLS_KEY) ?: 0 else 0
        val server = if (store.getString(SERVER_DAY_KEY) == day) store.getInt(SERVER_COUNT_KEY) ?: 0 else 0
        return maxOf(local, server)
    }

    companion object {
        const val DEFAULT_DAILY_LIMIT = 10
        const val DAY_KEY = "stormglass.usage.day"
        const val CALLS_KEY = "stormglass.usage.calls"
        const val FINGERPRINT_KEY = "stormglass.usage.key"
        const val QUOTA_KEY = "stormglass.usage.quota"
        const val SERVER_COUNT_KEY = "stormglass.usage.server.count"
        const val SERVER_DAY_KEY = "stormglass.usage.server.day"

        fun fingerprint(apiKey: String): String =
            MessageDigest.getInstance("SHA-256").digest(apiKey.toByteArray()).take(8).joinToString("") { String.format(Locale.US, "%02x", it) }

        fun day(millis: Long): String {
            val date = Instant.ofEpochMilli(millis).atOffset(ZoneOffset.UTC)
            return String.format(Locale.US, "%04d-%02d-%02d", date.year, date.monthValue, date.dayOfMonth)
        }
    }
}
