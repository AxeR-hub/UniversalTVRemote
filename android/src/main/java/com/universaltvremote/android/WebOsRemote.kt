package com.universaltvremote.android

import android.content.Context
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.security.MessageDigest
import java.security.cert.X509Certificate
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/** webOS SSAP control channel, pairing approval and TLS certificate pinning. */
class WebOsRemote(context: Context, private val host: String) {
    private val credentials = EncryptedCredentialStore(context, "webos", host, "webos_${hostKey(host)}")
    private var socket: WebSocket? = null
    @Volatile private var pointerSocket: WebSocket? = null
    private val pending = ConcurrentHashMap<String, CompletableFuture<JSONObject>>()
    @Volatile private var connected = false
    @Volatile private var requestId = 0

    fun pair(timeoutSeconds: Long = 35) {
        credentials.remove("client_key"); credentials.remove("cert_pin")
        open(pairing = true, timeoutSeconds = timeoutSeconds)
        disconnect()
    }

    fun connect() { open(pairing = false, timeoutSeconds = 15) }

    private fun open(pairing: Boolean, timeoutSeconds: Long) {
        val done = CountDownLatch(1)
        var clientKey = credentials.get("client_key")
        var certPin = credentials.get("cert_pin")
        var error: String? = null
        val trust = object : X509TrustManager {
            override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val cert = chain?.firstOrNull() ?: throw IllegalStateException("webOS не прислал сертификат")
                val nextPin = Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(cert.encoded))
                if (!pairing) require(nextPin == certPin) { "Сертификат webOS изменился" }
                certPin = nextPin
            }
        }
        val ssl = SSLContext.getInstance("TLS").apply { init(null, arrayOf<TrustManager>(trust), null) }
        val request = Request.Builder().url("wss://${hostAuthority(host)}:3001").build()
        val http = OkHttpClient.Builder().sslSocketFactory(ssl.socketFactory, trust)
            .hostnameVerifier { _, _ -> true }.readTimeout(0, TimeUnit.MILLISECONDS).build()
        socket = http.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                val payload = if (clientKey != null) JSONObject().put("client-key", clientKey) else JSONObject()
                    .put("forcePairing", false).put("manifest", JSONObject()
                        .put("manifestVersion", 1).put("signing", "required")
                        .put("permissions", org.json.JSONArray(listOf("LAUNCH", "LAUNCH_WEBAPP", "APP_TO_APP", "CONTROL_AUDIO", "CONTROL_DISPLAY", "READ_CURRENT_CHANNEL", "READ_INSTALLED_APPS", "WRITE_NOTIFICATION_TOAST", "WRITE_SETTINGS", "READ_SETTINGS", "INPUT_POINTER", "INPUT_MEDIA_PLAYBACK", "INPUT_CONTROL_APPS")))
                        .put("permissionsPolldr", org.json.JSONArray(listOf("*"))))
                webSocket.send(JSONObject().put("type", "register").put("payload", payload).toString())
            }
            override fun onMessage(webSocket: WebSocket, text: String) {
                runCatching {
                    val root = JSONObject(text)
                    if (root.optString("type") == "registered") {
                        val payload = root.optJSONObject("payload") ?: JSONObject()
                        val key = payload.optString("client-key").takeIf { it.isNotBlank() }
                        if (pairing) check(key != null) { "webOS не подтвердил регистрацию клиента" }
                        if (key != null) { clientKey = key; check(credentials.put("client_key", key)) { "Не удалось сохранить client key webOS" } }
                        certPin?.let { check(credentials.put("cert_pin", it)) { "Не удалось сохранить TLS pin webOS" } }
                        connected = true; done.countDown()
                    } else if (root.optString("type") == "error") {
                        val id = root.optString("id")
                        if (id.isNotBlank()) pending.remove(id)?.completeExceptionally(IllegalStateException(root.optJSONObject("payload")?.optString("error") ?: "Ошибка webOS"))
                        else { error = root.optJSONObject("payload")?.optString("error") ?: "Ошибка webOS"; done.countDown() }
                    } else {
                        root.optString("id").takeIf { it.isNotBlank() }?.let { id -> pending.remove(id)?.complete(root) }
                    }
                }.onFailure { error = it.message; done.countDown() }
            }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { error = t.message; done.countDown() }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) { connected = false; if (done.count > 0) { error = "webOS закрыл соединение"; done.countDown() } }
        })
        check(done.await(timeoutSeconds, TimeUnit.SECONDS)) { "Истекло время регистрации webOS" }
        error?.let { socket?.close(1000, "registration failed"); throw IllegalStateException(it) }
        check(clientKey != null) { "Сопряжение webOS не завершено" }
        if (!pairing) runCatching { openPointerSocket() }
    }

    fun press(name: String) = send(JSONObject().put("type", "button").put("payload", JSONObject().put("name", name)))
    fun text(value: String) { request("ssap://com.webos.service.ime/registerRemoteKeyboard", JSONObject()); request("ssap://com.webos.service.ime/insertText", JSONObject().put("text", value)) }
    fun volume(percent: Int) = request("ssap://audio/setVolume", JSONObject().put("volume", percent.coerceIn(0, 100)))
    fun launch(appId: String) = request("ssap://system.launcher/open", JSONObject().put("id", appId))
    fun power() = press("POWER")
    val hasPointer: Boolean get() = connected && pointerSocket != null
    fun pointer(dx: Int, dy: Int) = pointerSocket?.send(JSONObject().put("type", "move").put("dx", dx).put("dy", dy).toString()) == true
    fun scrollPointer(dx: Int, dy: Int) = pointerSocket?.send(JSONObject().put("type", "scroll").put("dx", dx).put("dy", dy).toString()) == true
    fun clickPointer() = pointerSocket?.send(JSONObject().put("type", "click").toString()) == true

    private fun request(uri: String, payload: JSONObject): JSONObject {
        check(connected) { "Нет соединения с webOS" }
        val id = (++requestId).toString()
        val future = CompletableFuture<JSONObject>()
        pending[id] = future
        check(socket?.send(JSONObject().put("type", "request").put("id", id).put("uri", uri).put("payload", payload).toString()) == true) { "Не удалось отправить запрос webOS" }
        return try { future.get(12, TimeUnit.SECONDS) } finally { pending.remove(id, future) }
    }

    private fun openPointerSocket() {
        val response = request("ssap://com.webos.service.networkinput/getPointerInputSocket", JSONObject())
        val path = response.optJSONObject("payload")?.optString("socketPath") ?: return
        val url = java.net.URL(path)
        require(url.protocol == "wss" && normalizedHost(url.host) == normalizedHost(host) && url.userInfo == null) { "Некорректный webOS pointer socket URL" }
        val pin = credentials.get("cert_pin") ?: error("TLS pin webOS отсутствует")
        val trust = object : X509TrustManager {
            override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val cert = chain?.firstOrNull() ?: throw IllegalStateException("Pointer socket не прислал сертификат")
                val digest = Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(cert.encoded))
                require(digest == pin) { "Сертификат pointer socket изменился" }
            }
        }
        val ssl = SSLContext.getInstance("TLS").apply { init(null, arrayOf<TrustManager>(trust), null) }
        val open = CountDownLatch(1); val failure = arrayOfNulls<String>(1); val closed = AtomicBoolean(false)
        val client = OkHttpClient.Builder().sslSocketFactory(ssl.socketFactory, trust).hostnameVerifier { _, _ -> true }.build()
        val candidate = client.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) = open.countDown()
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { failure[0] = t.message; closed.set(true); if (pointerSocket === webSocket) pointerSocket = null; open.countDown() }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                closed.set(true)
                if (pointerSocket === webSocket) pointerSocket = null
                if (open.count > 0) { failure[0] = "Pointer socket закрыл соединение"; open.countDown() }
            }
        })
        if (!open.await(10, TimeUnit.SECONDS)) {
            candidate.cancel()
            throw IllegalStateException("Таймаут подключения pointer socket")
        }
        failure[0]?.let {
            candidate.cancel()
            throw IllegalStateException(it)
        }
        check(!closed.get()) { candidate.cancel(); "Pointer socket закрыл соединение" }
        pointerSocket = candidate
        if (closed.get()) {
            if (pointerSocket === candidate) pointerSocket = null
            candidate.cancel()
            error("Pointer socket закрыл соединение")
        }
    }
    private fun send(json: JSONObject) { check(connected && socket?.send(json.toString()) == true) { "Нет соединения с webOS" } }
    fun disconnect() { connected = false; pointerSocket?.close(1000, "user disconnect"); pointerSocket = null; socket?.close(1000, "user disconnect"); socket = null; pending.clear() }
}

private fun hostKey(host: String): String = MessageDigest.getInstance("SHA-256")
    .digest(host.trim().lowercase().toByteArray(Charsets.UTF_8))
    .joinToString("") { "%02x".format(it) }
