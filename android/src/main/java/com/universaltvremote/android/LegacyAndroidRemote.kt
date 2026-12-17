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

/** Android TV Remote v1. All calls that perform network IO are blocking and must run off main. */
class LegacyAndroidRemote(context: Context, private val endpoint: TvEndpoint) {
    private val credentials = Store(context.applicationContext, endpoint.host)
    private var socket: SSLSocket? = null
    private val outputLock = Any()

    fun pair(pin: String) {
        require(pin.matches(Regex("(?i)[0-9a-f]{4}"))) { "Введите 4-значный legacy-код с экрана ТВ" }
        val pair = credentials.keyPair() ?: newPair().also(credentials::saveKeyPair)
        val cert = credentials.clientCertificate() ?: certificate(pair).also(credentials::saveClientCertificate)
        val tls = ssl(pair, cert, null).socketFactory.createSocket() as SSLSocket
        socket = tls
        try {
            tls.connect(InetSocketAddress(endpoint.host, 6467), 8000)
            tls.soTimeout = 12_000
            tls.startHandshake()
            val input = DataInputStream(tls.inputStream)
            val out = DataOutputStream(tls.outputStream)
            out.write(jsonFrame(10, mapOf("service_name" to "androidtvremote", "client_name" to "TVRemote-Android")))
            expectPair(input, 11)
            val encoding = mapOf("symbol_length" to 4, "type" to 3)
            out.write(jsonFrame(20, mapOf("output_encodings" to listOf(encoding), "input_encodings" to listOf(encoding), "preferred_role" to 1)))
            expectPair(input, 20)
            out.write(jsonFrame(30, mapOf("encoding" to encoding, "client_role" to 1)))
            expectPair(input, 31)
            val tvCert = tls.session.peerCertificates.first() as X509Certificate
            val clientRsa = pair.public as java.security.interfaces.RSAPublicKey
            val tvRsa = tvCert.publicKey as java.security.interfaces.RSAPublicKey
            val nonce = pin.takeLast(2).toInt(16).toByte()
            val inputBytes = unsigned(clientRsa.modulus) + byteArrayOf(1, 0, 1) + unsigned(tvRsa.modulus) + byteArrayOf(1, 0, 1, nonce)
            val digest = MessageDigest.getInstance("SHA-256").digest(inputBytes)
            check((digest[0].toInt() and 255) == pin.take(2).toInt(16)) { "Контрольный код не совпадает с ТВ" }
            out.write(jsonFrame(40, mapOf("secret" to Base64.getEncoder().encodeToString(digest))))
            expectPair(input, 41)
            credentials.saveServerCertificate(tvCert.encoded)
        } finally { tls.close(); socket = null }
    }

    fun connect() {
        val pair = credentials.keyPair() ?: error("Сначала выполните сопряжение")
        val cert = credentials.clientCertificate() ?: error("Сертификат клиента не найден")
        val pin = credentials.serverCertificate() ?: error("Сертификат ТВ не найден")
        val tls = ssl(pair, cert, pin).socketFactory.createSocket() as SSLSocket
        socket = tls
        try {
            tls.connect(InetSocketAddress(endpoint.host, 6466), 8000)
            tls.soTimeout = 10_000
            tls.startHandshake()
            val out = DataOutputStream(tls.outputStream)
            synchronized(outputLock) { out.write(CONFIG); out.flush() }
            val input = DataInputStream(tls.inputStream)
            val first = readCommandFrame(input)
            check(first.size >= 4 && first[0] == 1.toByte() && first[1] == 7.toByte()) { "Android TV v1 не подтвердил конфигурацию" }
            readCommandFrame(input)
            readCommandFrame(input)
            tls.soTimeout = 0
        } catch (error: Throwable) { tls.close(); socket = null; throw error }
    }

    fun press(key: AndroidRemote.RemoteKey) {
        val tls = socket ?: error("Нет соединения")
        configure(tls)
        val code = when (key) {
            AndroidRemote.RemoteKey.BACK -> 4; AndroidRemote.RemoteKey.HOME -> 3
            AndroidRemote.RemoteKey.UP -> 19; AndroidRemote.RemoteKey.DOWN -> 20
            AndroidRemote.RemoteKey.LEFT -> 21; AndroidRemote.RemoteKey.RIGHT -> 22
            AndroidRemote.RemoteKey.OK -> 23; AndroidRemote.RemoteKey.VOLUME_UP -> 24
            AndroidRemote.RemoteKey.VOLUME_DOWN -> 25; AndroidRemote.RemoteKey.POWER -> 26
            AndroidRemote.RemoteKey.SEARCH -> 84; AndroidRemote.RemoteKey.PLAY_PAUSE -> 85
            AndroidRemote.RemoteKey.MUTE -> 164; AndroidRemote.RemoteKey.SOURCE -> 178
            AndroidRemote.RemoteKey.MENU -> 82; AndroidRemote.RemoteKey.CHANNEL_UP -> 166
            AndroidRemote.RemoteKey.CHANNEL_DOWN -> 167; AndroidRemote.RemoteKey.INFO -> 165
            AndroidRemote.RemoteKey.STOP -> 86; AndroidRemote.RemoteKey.REWIND -> 89
            AndroidRemote.RemoteKey.FAST_FORWARD -> 90; AndroidRemote.RemoteKey.TCL_SETTINGS -> error("Эта команда не поддерживается Android TV Remote v1")
        }
        synchronized(outputLock) {
            val out = DataOutputStream(tls.outputStream)
            out.write(keyFrame(code, true)); out.flush()
            Thread.sleep(100)
            out.write(keyFrame(code, false)); out.flush()
        }
    }

    fun sendText(@Suppress("UNUSED_PARAMETER") text: String): Nothing = error("Android TV Remote v1 не поддерживает ввод текста")
    fun close() { socket?.close(); socket = null }

    private fun configure(tls: SSLSocket) {
        synchronized(outputLock) {
            val out = DataOutputStream(tls.outputStream)
            out.write(CONFIG); out.flush()
            val input = DataInputStream(tls.inputStream)
            val first = readCommandFrame(input)
            check(first.size >= 4 && first[0] == 1.toByte() && first[1] == 7.toByte()) { "Android TV v1 не подтвердил конфигурацию" }
            readCommandFrame(input)
            readCommandFrame(input)
        }
    }

    private fun expectPair(input: DataInputStream, expectedType: Int) {
        val size = input.readInt()
        require(size in 1..1_000_000) { "Некорректная длина pairing-кадра" }
        val json = String(ByteArray(size).also(input::readFully), Charsets.UTF_8)
        val type = Regex("\\\"type\\\"\\s*:\\s*(\\d+)").find(json)?.groupValues?.get(1)?.toInt()
        val status = Regex("\\\"status\\\"\\s*:\\s*(\\d+)").find(json)?.groupValues?.get(1)?.toInt()
        check(type == expectedType && status == 200) { "Неверный pairing-ответ ТВ (ожидался $expectedType)" }
    }

    private fun ssl(pair: KeyPair, cert: X509Certificate, pinned: ByteArray?) = SSLContext.getInstance("TLS").apply {
        val km = object : X509KeyManager {
            override fun getClientAliases(keyType: String?, issuers: Array<out java.security.Principal>?) = arrayOf("tv")
            override fun chooseClientAlias(keyType: Array<out String>?, issuers: Array<out java.security.Principal>?, socket: java.net.Socket?) = "tv"
            override fun getServerAliases(keyType: String?, issuers: Array<out java.security.Principal>?) = null
            override fun chooseServerAlias(keyType: String?, issuers: Array<out java.security.Principal>?, socket: java.net.Socket?) = null
            override fun getCertificateChain(alias: String?) = arrayOf(cert)
            override fun getPrivateKey(alias: String?) = pair.private
        }
        val tm = object : X509TrustManager {
            override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                if (pinned != null) require(chain?.firstOrNull()?.encoded?.contentEquals(pinned) == true) { "Сертификат ТВ изменился" }
            }
        }
        init(arrayOf<KeyManager>(km), arrayOf(tm), SecureRandom())
    }

    private class Store(context: Context, host: String) {
        private val id = MessageDigest.getInstance("SHA-256").digest(host.trim().lowercase().toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
        private val prefs = context.getSharedPreferences("remote_v1_$id", Context.MODE_PRIVATE)
        private val alias = "tvremote.v1.$id"
        private fun key(): SecretKey {
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            (ks.getKey(alias, null) as? SecretKey)?.let { return it }
            return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply { init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT).setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build()) }.generateKey()
        }
        private fun put(name: String, data: ByteArray) { val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }; prefs.edit().putString(name, Base64.getEncoder().encodeToString(c.iv + c.doFinal(data))).apply() }
        private fun get(name: String): ByteArray? = runCatching { val b = Base64.getDecoder().decode(prefs.getString(name, null) ?: return null); Cipher.getInstance("AES/GCM/NoPadding").run { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, b.copyOfRange(0, 12))); doFinal(b.copyOfRange(12, b.size)) } }.getOrNull()
        fun saveKeyPair(p: KeyPair) { put("priv", p.private.encoded); put("pub", p.public.encoded) }
        fun keyPair(): KeyPair? = runCatching { val f = java.security.KeyFactory.getInstance("RSA"); KeyPair(f.generatePublic(java.security.spec.X509EncodedKeySpec(get("pub")!!)), f.generatePrivate(java.security.spec.PKCS8EncodedKeySpec(get("priv")!!))) }.getOrNull()
        fun saveClientCertificate(c: X509Certificate) = put("cert", c.encoded)
        fun clientCertificate() = get("cert")?.let { java.security.cert.CertificateFactory.getInstance("X.509").generateCertificate(ByteArrayInputStream(it)) as X509Certificate }
        fun saveServerCertificate(b: ByteArray) = put("server", b)
        fun serverCertificate() = get("server")
    }

    companion object {
        private val CONFIG = byteArrayOf(1,0,0,21,0,0,0,1,0,0,0,1,32,3,0,0,0,0,0,0,4,116,101,115,116)
        private fun newPair() = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
        private fun certificate(p: KeyPair): X509Certificate { val n = X500Name("CN=TVRemote-Android"); val now = System.currentTimeMillis(); val b = JcaX509v3CertificateBuilder(n, BigInteger(64, SecureRandom()), java.util.Date(now-60000), java.util.Date(now+3650L*86400000), n, p.public); return JcaX509CertificateConverter().getCertificate(b.build(JcaContentSignerBuilder("SHA256withRSA").build(p.private))) }
        private fun unsigned(n: BigInteger): ByteArray { val b=n.toByteArray(); return if (b.size>1 && b[0]==0.toByte()) b.copyOfRange(1,b.size) else b }
        private fun jsonFrame(type: Int, payload: Map<String, Any>): ByteArray {
            val payloadJson = payload.entries.joinToString(",") { (k,v) -> "\"$k\":" + when(v) { is String -> "\"$v\""; is Number -> v.toString(); is List<*> -> v.joinToString(prefix="[",postfix="]") { item -> (item as Map<*,*>).entries.joinToString(prefix="{",postfix="}") { "\"${it.key}\":${it.value}" } }; else -> v.toString() } }
            val body = "{\"protocol_version\":1,\"payload\":{$payloadJson},\"type\":$type,\"status\":200}".toByteArray()
            return byteArrayOf((body.size ushr 24).toByte(),(body.size ushr 16).toByte(),(body.size ushr 8).toByte(),body.size.toByte()) + body
        }
        private fun readCommandFrame(input: DataInputStream): ByteArray { val h=ByteArray(4); input.readFully(h); require(h[0]==1.toByte()) { "Некорректный legacy-кадр" }; val size=((h[2].toInt() and 255) shl 8) or (h[3].toInt() and 255); require(size<=65535); return h + ByteArray(size).also(input::readFully) }
        private fun keyFrame(code: Int, down: Boolean): ByteArray { val state=if(down) byteArrayOf(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,code.toByte()) else byteArrayOf(0,0,0,0,0,0,0,1,0,0,0,1,0,0,0,code.toByte()); return byteArrayOf(1,2,0,16)+state }
    }
}
