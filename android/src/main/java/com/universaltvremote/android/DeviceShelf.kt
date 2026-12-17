package com.universaltvremote.android

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/** Local device history/favorites. Stores only endpoints, never pairing secrets. */
class DeviceShelf(context: Context) {
    private val prefs = context.getSharedPreferences("device_shelf", Context.MODE_PRIVATE)

    fun id(endpoint: TvEndpoint): String = "${endpoint.protocol.name}|${endpoint.host.lowercase()}|${endpoint.port}"

    @Synchronized fun load(): List<TvEndpoint> = runCatching {
        val array = JSONArray(prefs.getString("devices", "[]"))
        (0 until array.length()).mapNotNull { i ->
            val row = array.optJSONObject(i) ?: return@mapNotNull null
            val protocol = runCatching { TvProtocol.valueOf(row.optString("protocol")) }.getOrDefault(TvProtocol.ANDROID_V2)
            TvEndpoint(row.optString("name"), row.optString("host"), row.optInt("port", 6466), protocol)
                .takeIf { it.host.isNotBlank() }
        }
    }.getOrDefault(emptyList())

    @Synchronized fun save(endpoint: TvEndpoint) {
        val rows = (load().filterNot { id(it) == id(endpoint) } + endpoint).takeLast(50)
        prefs.edit().putString("devices", JSONArray().apply {
            rows.forEach { put(JSONObject().put("name", it.name).put("host", it.host).put("port", it.port).put("protocol", it.protocol.name)) }
        }.toString()).apply()
    }

    @Synchronized fun remove(endpoint: TvEndpoint) {
        val remain = load().filterNot { id(it) == id(endpoint) }
        prefs.edit().putString("devices", JSONArray().apply {
            remain.forEach { put(JSONObject().put("name", it.name).put("host", it.host).put("port", it.port).put("protocol", it.protocol.name)) }
        }.toString()).apply()
        prefs.edit().putStringSet("favorites", favorites() - id(endpoint)).apply()
    }

    fun favorites(): Set<String> = prefs.getStringSet("favorites", emptySet())?.toSet() ?: emptySet()

    @Synchronized fun toggleFavorite(endpoint: TvEndpoint): Set<String> {
        val next = favorites().toMutableSet()
        if (!next.add(id(endpoint))) next.remove(id(endpoint))
        prefs.edit().putStringSet("favorites", next).apply()
        return next
    }
}
