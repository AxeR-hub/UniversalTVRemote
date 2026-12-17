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
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/** Samsung Tizen remote-control channel. A first connection is allowed only while pairing;
 * its TLS certificate is pinned per TV host and required for later connections. */
class TizenRemote(context: Context, private val host: String) {
    private val credentials = EncryptedCredentialStore(context, "tizen", host, "tizen_${hostKey(host)}")
    private var socket: WebSocket? = null
    private var connected = false
    private var pointerX = 540
    private var pointerY = 540

    fun pair(timeoutSeconds: Long = 30): String {
        credentials.remove("token"); credentials.remove("cert")
        val outcome = open(pairing = true, timeoutSeconds = timeoutSeconds)
        check(credentials.put("token", outcome.first) && credentials.put("cert", outcome.second)) { "Не удалось сохранить данные сопряжения Samsung" }
        socket?.close(1000, "pairing complete")
        socket = null
        return outcome.first
    }

    fun connect() {
        check(credentials.get("token") != null) { "Сначала сопрягите телевизор" }
        open(pairing = false, timeoutSeconds = 12)
        connected = true
    }

    private fun open(pairing: Boolean, timeoutSeconds: Long): Pair<String, String> {
        val received = CountDownLatch(1)
        var resultToken = credentials.get("token") ?: ""
        var certPin = credentials.get("cert") ?: ""
        var failure: String? = null
        val trust = object : X509TrustManager {
            override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val cert = chain?.firstOrNull() ?: error("Samsung не прислал сертификат")
                val digest = Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(cert.encoded))
                if (!pairing) require(digest == certPin) { "Сертификат Samsung изменился" }
                certPin = digest
            }
        }
        val ssl = SSLContext.getInstance("TLS").apply { init(null, arrayOf<TrustManager>(trust), null) }
        val name = Base64.getEncoder().encodeToString("TV Remote".toByteArray())
        val tokenQuery = if (pairing || resultToken.isEmpty()) "" else "&token=${java.net.URLEncoder.encode(resultToken, "UTF-8")}"
        val request = Request.Builder().url("wss://${hostAuthority(host)}:8002/api/v2/channels/samsung.remote.control?name=$name$tokenQuery").build()
        val client = OkHttpClient.Builder().sslSocketFactory(ssl.socketFactory, trust).hostnameVerifier { _, _ -> true }.readTimeout(0, TimeUnit.MILLISECONDS).build()
        socket = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) = Unit
            override fun onMessage(webSocket: WebSocket, text: String) {
                runCatching {
                    val root = JSONObject(text)
                    if (root.optString("event") == "ms.channel.connect") {
                        val payload = root.optJSONObject("data") ?: JSONObject()
                        val next = payload.optString("token")
                        if (pairing) check(next.isNotEmpty()) { "Samsung не выдал токен сопряжения" }
                        if (next.isNotEmpty()) resultToken = next
                        received.countDown()
                    }
                }.onFailure { failure = it.message; received.countDown() }
            }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { failure = t.message; received.countDown() }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) { if (received.count > 0) { failure = "Подтвердите подключение на Samsung TV"; received.countDown() } }
        })
        check(received.await(timeoutSeconds, TimeUnit.SECONDS)) { "Истекло время ожидания подтверждения Samsung TV" }
        failure?.let { socket?.close(1000, "pair failed"); throw IllegalStateException(it) }
        return resultToken to certPin
    }

    fun press(keyName: String) = send("ms.remote.control", JSONObject().put("Cmd", "Click").put("DataOfCmd", keyName).put("Option", "false").put("TypeOfRemote", "SendRemoteKey"))
    fun release(keyName: String) = send("ms.remote.control", JSONObject().put("Cmd", "Release").put("DataOfCmd", keyName).put("Option", "false").put("TypeOfRemote", "SendRemoteKey"))
    fun text(value: String) {
        val encoded = Base64.getEncoder().encodeToString(value.toByteArray(Charsets.UTF_8))
        send("ms.remote.control", JSONObject().put("Cmd", encoded).put("DataOfCmd", "base64").put("TypeOfRemote", "SendInputString"))
        send("ms.remote.control", JSONObject().put("TypeOfRemote", "SendInputEnd"))
    }
    fun move(dx: Int, dy: Int) {
        pointerX = (pointerX + dx).coerceIn(0, 1920); pointerY = (pointerY + dy).coerceIn(0, 1080)
        send("ms.remote.control", JSONObject().put("Cmd", "Move").put("Position", JSONObject().put("x", pointerX).put("y", pointerY).put("Time", "0")).put("TypeOfRemote", "ProcessMouseDevice"))
    }
    fun clickPointer() = send("ms.remote.control", JSONObject().put("Cmd", "LeftClick").put("TypeOfRemote", "ProcessMouseDevice"))
    fun launch(appId: String) = send("ms.channel.emit", JSONObject().put("event", "ed.apps.launch").put("to", "host").put("data", JSONObject().put("appId", appId).put("action_type", "NATIVE_LAUNCH")))
    private fun send(method: String, params: JSONObject) { check(connected) { "Нет соединения с телевизором" }; check(socket?.send(JSONObject().put("method", method).put("params", params).toString()) == true) { "Не удалось отправить команду" } }
    fun disconnect() { connected = false; socket?.close(1000, "user disconnect"); socket = null }
}

private fun hostKey(host: String): String = MessageDigest.getInstance("SHA-256")
    .digest(host.trim().lowercase().toByteArray(Charsets.UTF_8))
    .joinToString("") { "%02x".format(it) }
