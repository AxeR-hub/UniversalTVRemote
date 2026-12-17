package com.universaltvremote.android

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.math.BigInteger
import java.net.InetSocketAddress
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.net.ssl.KeyManager
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509KeyManager
import javax.net.ssl.X509TrustManager
import org.bouncycastle.asn1.x500.X500Name
import org.bouncycastle.cert.jcajce.JcaX509CertificateConverter
import org.bouncycastle.cert.jcajce.JcaX509v3CertificateBuilder
import org.bouncycastle.operator.jcajce.JcaContentSignerBuilder

enum class TvProtocol { ANDROID_V2, ANDROID_V1, TIZEN, WEBOS }
data class TvEndpoint(val name: String, val host: String, val port: Int = 6466, val protocol: TvProtocol = TvProtocol.ANDROID_V2)

/** Minimal Android TV Remote v2 client. Pairing is deliberately explicit and the TV certificate
 * is pinned after the user confirms the displayed six-character code. */
class AndroidRemote(context: Context, private val endpoint: TvEndpoint) {
    private val credentials = Credentials(context.applicationContext, endpoint.host)
    private val writeLock = Any()
    private var socket: SSLSocket? = null
    @Volatile private var reading = false
    @Volatile private var imeCounter = 0
    @Volatile private var fieldCounter = 0
    @Volatile private var hasTextField = false

    fun pair(pin: String) {
        require(pin.matches(Regex("(?i)[0-9a-f]{6}"))) { "Введите 6-значный код с экрана телевизора" }
        val keyPair = credentials.keyPair() ?: createKeyPair().also { credentials.saveKeyPair(it) }
        val clientCert = credentials.clientCertificate() ?: selfSignedCertificate(keyPair).also { credentials.saveClientCertificate(it) }
        val context = tlsContext(keyPair, clientCert, null)
        val tls = context.socketFactory.createSocket() as SSLSocket
        socket = tls
        tls.connect(InetSocketAddress(endpoint.host, 6467), 8000)
        tls.soTimeout = 15000
        tls.startHandshake()
        val input = DataInputStream(tls.inputStream)
        val output = DataOutputStream(tls.outputStream)
        writeFrame(output, pairingRequest("atvremote", "TVRemote-Android"))
        val requestAck = readProto(input)
        check(pairingStatus(requestAck) == 200L && payloadField(requestAck) == 11) { "Телевизор отклонил запрос сопряжения" }
        // PairingOption.encoding is a nested message in field 1. Do not wrap
        // that message in a second field-1 envelope (the TV rejects it).
        writeFrame(output, outer(20, bytes(1, int(1, 3) + int(2, 6)) + int(3, 1)))
        check(payloadField(readProto(input)) == 20) { "Ответ ТВ на параметры сопряжения не распознан" }
        writeFrame(output, outer(30, bytes(1, int(1, 3) + int(2, 6)) + int(2, 1)))
        check(payloadField(readProto(input)) == 31) { "Ответ ТВ на конфигурацию сопряжения не распознан" }
        val tvCert = tls.session.peerCertificates.first() as X509Certificate
        val digest = pairingDigest(keyPair.public as java.security.interfaces.RSAPublicKey,
            tvCert.publicKey as java.security.interfaces.RSAPublicKey, pin)
        writeFrame(output, outer(40, bytes(1, digest)))
        val ack = readProto(input)
        check(pairingStatus(ack) == 200L && payloadField(ack) == 41) { "Код сопряжения неверен или ТВ отклонил его" }
        credentials.saveServerCertificate(tvCert.encoded)
        tls.close()
        socket = null
    }

    fun connect() {
        val keyPair = credentials.keyPair() ?: error("Сначала выполните сопряжение")
        val clientCert = credentials.clientCertificate() ?: error("Сертификат клиента не найден; выполните сопряжение заново")
        val pinned = credentials.serverCertificate() ?: error("Сертификат ТВ не найден; выполните сопряжение заново")
        val tls = tlsContext(keyPair, clientCert, pinned).socketFactory.createSocket() as SSLSocket
        socket = tls
        tls.connect(InetSocketAddress(endpoint.host, endpoint.port), 8000)
        tls.soTimeout = 15000
        tls.startHandshake()
        val input = DataInputStream(tls.inputStream)
        val output = DataOutputStream(tls.outputStream)
        var features = 0
        while (true) {
            val message = readProto(input)
            when (payloadField(message)) {
                1 -> {
                    features = firstVarint(bytesField(message, 1) ?: byteArrayOf())?.toInt() ?: 0
                    val active = features and (1 or 2 or 4 or 32 or 512)
                    check(active and 2 != 0) { "Телевизор не поддерживает команды пульта" }
                    writeFrame(output, remoteConfigure(active))
                }
                2 -> writeFrame(output, remoteSetActive(features and (1 or 2 or 4 or 32 or 512)))
                8 -> firstVarint(bytesField(message, 8) ?: byteArrayOf())?.let { writeFrame(output, remotePing(it.toInt())) }
                40 -> {
                    tls.soTimeout = 0
                    reading = true
                    Thread {
                        while (reading) runCatching {
                            val event = readProto(input)
                            updateImeState(event)
                            if (payloadField(event) == 8) {
                                firstVarint(bytesField(event, 8) ?: byteArrayOf())?.let { sendFrame(output, remotePing(it.toInt())) }
                            }
                        }.onFailure { reading = false }
                    }.apply { name = "android-tv-remote-reader"; isDaemon = true; start() }
                    return
                }
            }
        }
    }

    @Synchronized fun press(key: RemoteKey) {
        val output = socket?.outputStream ?: error("Нет соединения с телевизором")
        val code = keyCode(key)
        if (key == RemoteKey.TCL_SETTINGS) {
            synchronized(writeLock) {
                val out = DataOutputStream(output)
                writeFrame(out, remoteKey(code, 1)); writeFrame(out, remoteKey(code, 2))
            }
            return
        }
        val direction = if (key == RemoteKey.SOURCE) 1 else 3
        sendFrame(DataOutputStream(output), remoteKey(code, direction))
        if (direction == 1) sendFrame(DataOutputStream(output), remoteKey(code, 2))
    }

    @Synchronized fun sendText(text: String) {
        if (text.isEmpty()) return
        check(hasTextField) { "Откройте поле ввода на телевизоре и повторите отправку" }
        val output = socket?.outputStream ?: error("Нет соединения с телевизором")
        val textObject = int(1, text.length) + int(2, text.length) + string(3, text)
        val edit = int(1, 1) + bytes(2, textObject)
        sendFrame(DataOutputStream(output), bytes(21, int(1, imeCounter) + int(2, fieldCounter) + bytes(3, edit)))
    }

    @Synchronized fun launchApp(id: String) {
        if (id == "settings") {
            sendRaw(bytes(10, int(1, 176) + int(2, 3)))
            return
        }
        val uri = when (id) {
            "youtube" -> "https://www.youtube.com"
            "netflix" -> "https://www.netflix.com/title"
            "prime" -> "https://app.primevideo.com"
            "spotify" -> "spotify://"
            "browser" -> "https://www.google.com"
            else -> error("Нет проверенной ссылки приложения")
        }
        sendRaw(bytes(90, string(1, uri)))
    }

    private fun sendRaw(payload: ByteArray) {
        val output = socket?.outputStream ?: error("Нет соединения с телевизором")
        sendFrame(DataOutputStream(output), payload)
    }

    private fun sendFrame(output: DataOutputStream, payload: ByteArray) = synchronized(writeLock) { writeFrame(output, payload) }

    private fun updateImeState(message: ByteArray) {
        val kind = payloadField(message)
        if (kind != 20 && kind != 22) return
        val payload = bytesField(message, kind) ?: return
        for (field in fields(payload)) {
            if (field.number == 1 && field.wire == 2) {
                firstVarint(bytesField(field.value, 1) ?: byteArrayOf())?.let { imeCounter = it.toInt() }
            } else if (field.number == 2 && field.wire == 2) {
                hasTextField = true
                for (status in fields(field.value)) {
                    if (status.number == 1 && status.wire == 0) firstVarint(status.value)?.let { fieldCounter = it.toInt() }
                }
            }
        }
    }

    fun close() { reading = false; socket?.close(); socket = null }

    enum class RemoteKey { UP, DOWN, LEFT, RIGHT, OK, BACK, HOME, MENU, POWER, VOLUME_UP, VOLUME_DOWN, MUTE, CHANNEL_UP, CHANNEL_DOWN, INFO, PLAY_PAUSE, STOP, REWIND, FAST_FORWARD, SOURCE, SEARCH, TCL_SETTINGS }

    private fun keyCode(key: RemoteKey) = when (key) {
        RemoteKey.BACK -> 4; RemoteKey.HOME -> 3; RemoteKey.UP -> 19; RemoteKey.DOWN -> 20
        RemoteKey.LEFT -> 21; RemoteKey.RIGHT -> 22; RemoteKey.OK -> 23; RemoteKey.VOLUME_UP -> 24
        RemoteKey.VOLUME_DOWN -> 25; RemoteKey.POWER -> 26; RemoteKey.SEARCH -> 84
        RemoteKey.PLAY_PAUSE -> 85; RemoteKey.STOP -> 86; RemoteKey.REWIND -> 89; RemoteKey.FAST_FORWARD -> 90
        RemoteKey.MENU -> 82; RemoteKey.CHANNEL_UP -> 166; RemoteKey.CHANNEL_DOWN -> 167
        RemoteKey.SOURCE -> 178; RemoteKey.MUTE -> 164; RemoteKey.INFO -> 165; RemoteKey.TCL_SETTINGS -> 4077
    }

    private fun tlsContext(pair: KeyPair, cert: X509Certificate, pin: ByteArray?): SSLContext {
        val keyManager = object : X509KeyManager {
            override fun getClientAliases(keyType: String?, issuers: Array<out java.security.Principal>?) = arrayOf("remote")
            override fun chooseClientAlias(keyType: Array<out String>?, issuers: Array<out java.security.Principal>?, socket: java.net.Socket?) = "remote"
            override fun getServerAliases(keyType: String?, issuers: Array<out java.security.Principal>?) = null
            override fun chooseServerAlias(keyType: String?, issuers: Array<out java.security.Principal>?, socket: java.net.Socket?) = null
            override fun getCertificateChain(alias: String?) = arrayOf(cert)
            override fun getPrivateKey(alias: String?) = pair.private
        }
        val trust = object : X509TrustManager {
            override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                if (pin != null) require(chain?.firstOrNull()?.encoded?.contentEquals(pin) == true) { "Сертификат телевизора изменился" }
            }
        }
        return SSLContext.getInstance("TLS").apply { init(arrayOf<KeyManager>(keyManager), arrayOf(trust), SecureRandom()) }
    }

    private fun pairingDigest(client: java.security.interfaces.RSAPublicKey, tv: java.security.interfaces.RSAPublicKey, pin: String): ByteArray {
        val bytes = ByteArrayOutputStream()
        bytes.write(unsigned(client.modulus)); bytes.write(unsigned(client.publicExponent))
        bytes.write(unsigned(tv.modulus)); bytes.write(unsigned(tv.publicExponent))
        bytes.write(pin.substring(2).chunked(2).map { it.toInt(16).toByte() }.toByteArray())
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes.toByteArray())
        require((digest[0].toInt() and 255) == pin.substring(0, 2).toInt(16)) { "Код сопряжения не совпадает с ТВ" }
        return digest
    }

    private fun unsigned(value: BigInteger): ByteArray { val raw = value.toByteArray(); return if (raw.size > 1 && raw[0] == 0.toByte()) raw.copyOfRange(1, raw.size) else raw }

    private class Credentials(private val context: Context, host: String) {
        private val hostKey = MessageDigest.getInstance("SHA-256").digest(host.trim().lowercase().toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
        private val prefs = context.getSharedPreferences("remote_credentials_$hostKey", Context.MODE_PRIVATE)
        private val alias = "tvremote.credentials.$hostKey"
        private fun secretKey(): SecretKey {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            (store.getKey(alias, null) as? SecretKey)?.let { return it }
            return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
                init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            }.generateKey()
        }
        private fun put(name: String, value: ByteArray) {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, secretKey()) }
            prefs.edit().putString(name, Base64.getEncoder().encodeToString(cipher.iv + cipher.doFinal(value))).apply()
        }
        private fun get(name: String): ByteArray? = runCatching {
            val blob = Base64.getDecoder().decode(prefs.getString(name, null) ?: return null)
            val iv = blob.copyOfRange(0, 12)
            Cipher.getInstance("AES/GCM/NoPadding").run { init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(128, iv)); doFinal(blob.copyOfRange(12, blob.size)) }
        }.getOrNull()
        fun saveKeyPair(pair: KeyPair) { put("private", pair.private.encoded); put("public", pair.public.encoded) }
        fun keyPair(): KeyPair? = runCatching {
            val factory = java.security.KeyFactory.getInstance("RSA")
            KeyPair(factory.generatePublic(java.security.spec.X509EncodedKeySpec(get("public")!!)), factory.generatePrivate(java.security.spec.PKCS8EncodedKeySpec(get("private")!!)))
        }.getOrNull()
        fun saveClientCertificate(cert: X509Certificate) = put("client_cert", cert.encoded)
        fun clientCertificate(): X509Certificate? = get("client_cert")?.let { java.security.cert.CertificateFactory.getInstance("X.509").generateCertificate(ByteArrayInputStream(it)) as X509Certificate }
        fun saveServerCertificate(cert: ByteArray) = put("server_cert", cert)
        fun serverCertificate() = get("server_cert")
    }

    companion object {
        private fun createKeyPair(): KeyPair = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
        private fun selfSignedCertificate(pair: KeyPair): X509Certificate {
            val name = X500Name("CN=TVRemote-Android")
            val now = System.currentTimeMillis()
            val builder = JcaX509v3CertificateBuilder(name, BigInteger(64, SecureRandom()), java.util.Date(now - 60_000), java.util.Date(now + 3650L * 86400000), name, pair.public)
            val signer = JcaContentSignerBuilder("SHA256withRSA").build(pair.private)
            return JcaX509CertificateConverter().getCertificate(builder.build(signer))
        }

        private fun varint(value: Long): ByteArray {
            var v = value; val out = ByteArrayOutputStream()
            while (v and -128L != 0L) { out.write(((v and 127L) or 128L).toInt()); v = v ushr 7 }
            out.write(v.toInt()); return out.toByteArray()
        }
        private fun int(field: Int, value: Int) = varint((field shl 3).toLong()) + varint(value.toLong())
        private fun bytes(field: Int, value: ByteArray) = varint(((field shl 3) or 2).toLong()) + varint(value.size.toLong()) + value
        private fun string(field: Int, value: String) = bytes(field, value.toByteArray(Charsets.UTF_8))
        private fun outer(field: Int, payload: ByteArray) = int(1, 2) + int(2, 200) + bytes(field, payload)
        private fun pairingRequest(service: String, client: String) = outer(10, string(1, service) + string(2, client))
        private fun remoteConfigure(features: Int) = bytes(1, int(1, features) + bytes(2, int(3, 1) + string(4, "1") + string(5, "atvremote") + string(6, "1.0.0")))
        private fun remoteSetActive(features: Int) = bytes(2, int(1, features))
        private fun remoteKey(code: Int, direction: Int) = bytes(10, int(1, code) + int(2, direction))
        private fun remotePing(value: Int) = bytes(9, int(1, value))
        private fun writeFrame(out: DataOutputStream, data: ByteArray) { out.write(varint(data.size.toLong())); out.write(data); out.flush() }
        private fun readProto(input: DataInputStream): ByteArray {
            var length = 0L; var shift = 0
            while (true) { val b = input.readUnsignedByte(); length = length or ((b and 127).toLong() shl shift); if (b and 128 == 0) break; shift += 7; require(shift < 64) }
            require(length in 1..65536) { "Размер ответа ТВ некорректен" }
            return ByteArray(length.toInt()).also { input.readFully(it) }
        }
        private data class Field(val number: Int, val wire: Int, val value: ByteArray)
        private fun fields(data: ByteArray): List<Field> {
            var i = 0; val out = mutableListOf<Field>()
            fun readVar(): Long { var v = 0L; var s = 0; while (i < data.size) { val b = data[i++].toInt() and 255; v = v or ((b and 127).toLong() shl s); if (b and 128 == 0) return v; s += 7 }; error("Invalid protobuf") }
            while (i < data.size) { val tag = readVar().toInt(); val n = tag ushr 3; val wire = tag and 7
                when (wire) {
                    0 -> { val start = i; readVar(); out += Field(n, wire, data.copyOfRange(start, i)) }
                    1, 5 -> { val size = if (wire == 1) 8 else 4; require(i + size <= data.size); out += Field(n, wire, data.copyOfRange(i, i + size)); i += size }
                    2 -> { val size = readVar().toInt(); require(size >= 0 && i + size <= data.size); out += Field(n, wire, data.copyOfRange(i, i + size)); i += size }
                    else -> error("Unsupported protobuf wire type $wire")
                }
            }; return out
        }
        private fun firstVarint(data: ByteArray): Long? { var result = 0L; var shift = 0; for (b0 in data) { val b = b0.toInt() and 255; result = result or ((b and 127).toLong() shl shift); if (b and 128 == 0) return result; shift += 7 }; return null }
        private fun bytesField(message: ByteArray, number: Int) = fields(message).lastOrNull { it.number == number && it.wire == 2 }?.value
        private fun payloadField(message: ByteArray) = fields(message).lastOrNull { it.wire == 2 }?.number ?: 0
        private fun pairingStatus(message: ByteArray) = fields(message).firstOrNull { it.number == 2 }?.let { firstVarint(it.value) } ?: 0L
    }
}
