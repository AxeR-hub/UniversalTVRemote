package com.universaltvremote.android

import android.util.Xml
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.xmlpull.v1.XmlPullParser
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.URL
import java.net.URLEncoder

data class DlnaEndpoint(val name: String, val host: String, val descriptionUrl: String)

/** Basic UPnP AVTransport/RenderingControl support matching the iOS DLNA driver's safe subset. */
class DlnaRemote(private val endpoint: DlnaEndpoint) {
    private var avTransport: URL? = null
    private var renderingControl: URL? = null

    suspend fun connect() = withContext(Dispatchers.IO) {
        val description = URL(endpoint.descriptionUrl)
        require(description.protocol == "http" && description.host.equals(endpoint.host, ignoreCase = true)) {
            "UPnP description URL must stay on the discovered device"
        }
        val xml = http(description)
        var base = endpoint.descriptionUrl.substringBeforeLast('/') + "/"
        var service: String? = null
        var control: String? = null
        val parser = Xml.newPullParser().apply { setInput(xml.reader()) }
        while (parser.eventType != XmlPullParser.END_DOCUMENT) {
            if (parser.eventType == XmlPullParser.START_TAG) {
                when (parser.name.substringAfter(':')) {
                    "URLBase" -> base = parser.nextText()
                    "serviceType" -> service = parser.nextText()
                    "controlURL" -> control = parser.nextText()
                }
            } else if (parser.eventType == XmlPullParser.END_TAG && parser.name.substringAfter(':') == "service") {
                val type = service.orEmpty(); val path = control
                if (!path.isNullOrBlank()) {
                    when {
                        type.contains(":AVTransport:") -> avTransport = resolveControl(base, path)
                        type.contains(":RenderingControl:") -> renderingControl = resolveControl(base, path)
                    }
                }
                service = null; control = null
            }
            parser.next()
        }
        check(avTransport != null || renderingControl != null) { "Устройство не предоставляет AVTransport или RenderingControl" }
    }

    suspend fun play(uri: String) = withContext(Dispatchers.IO) {
        val url = avTransport ?: error("DLNA не подключён")
        soap(url, "AVTransport", "SetAVTransportURI", "<InstanceID>0</InstanceID><CurrentURI>${escape(uri)}</CurrentURI><CurrentURIMetaData></CurrentURIMetaData>")
        soap(url, "AVTransport", "Play", "<InstanceID>0</InstanceID><Speed>1</Speed>")
    }

    suspend fun playback(action: PlaybackAction) = withContext(Dispatchers.IO) {
        val url = avTransport ?: error("DLNA не поддерживает воспроизведение")
        when (action) {
            PlaybackAction.PLAY -> soap(url, "AVTransport", "Play", "<InstanceID>0</InstanceID><Speed>1</Speed>")
            PlaybackAction.PAUSE -> soap(url, "AVTransport", "Pause", "<InstanceID>0</InstanceID>")
            PlaybackAction.STOP -> soap(url, "AVTransport", "Stop", "<InstanceID>0</InstanceID>")
            PlaybackAction.REWIND -> seek(url, "-00:00:15")
            PlaybackAction.FAST_FORWARD -> seek(url, "+00:00:15")
        }
    }

    suspend fun volume(percent: Int) = withContext(Dispatchers.IO) {
        val url = renderingControl ?: error("DLNA не поддерживает громкость")
        soap(url, "RenderingControl", "SetVolume", "<InstanceID>0</InstanceID><Channel>Master</Channel><DesiredVolume>${percent.coerceIn(0, 100)}</DesiredVolume>")
    }

    suspend fun mute(enabled: Boolean) = withContext(Dispatchers.IO) {
        val url = renderingControl ?: error("DLNA не поддерживает отключение звука")
        soap(url, "RenderingControl", "SetMute", "<InstanceID>0</InstanceID><Channel>Master</Channel><DesiredMute>${if (enabled) 1 else 0}</DesiredMute>")
    }

    private fun seek(url: URL, target: String) = soap(url, "AVTransport", "Seek", "<InstanceID>0</InstanceID><Unit>REL_TIME</Unit><Target>$target</Target>")
    private fun resolveControl(base: String, path: String): URL {
        val url = URL(URL(base), path)
        require(url.protocol == "http" && url.host.equals(endpoint.host, ignoreCase = true)) {
            "UPnP control URL must stay on the discovered device"
        }
        return url
    }
    private fun soap(url: URL, service: String, action: String, body: String) {
        require(url.protocol == "http" && url.host.equals(endpoint.host, ignoreCase = true)) {
            "DLNA SOAP URL must stay on the discovered device"
        }
        val serviceType = if (service == "AVTransport") "urn:schemas-upnp-org:service:AVTransport:1" else "urn:schemas-upnp-org:service:RenderingControl:1"
        val payload = """<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:$action xmlns:u="$serviceType">$body</u:$action></s:Body></s:Envelope>"""
        val connection = url.openConnection() as HttpURLConnection
        try {
            connection.requestMethod = "POST"; connection.connectTimeout = 5000; connection.readTimeout = 5000
            connection.instanceFollowRedirects = false
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "text/xml; charset=\"utf-8\"")
            connection.setRequestProperty("SOAPAction", "\"$serviceType#$action\"")
            connection.outputStream.use { it.write(payload.toByteArray()) }
            val status = connection.responseCode
            if (status !in 200..299) {
                connection.errorStream?.use { readBoundedStream(it, MAX_XML_BYTES) }
                error("DLNA $action завершился HTTP $status")
            }
            connection.inputStream.use { readBoundedStream(it, MAX_XML_BYTES) }
        } finally { connection.disconnect() }
    }

    private fun http(url: URL): String {
        val connection = url.openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 5000; connection.readTimeout = 5000
            connection.instanceFollowRedirects = false
            val status = connection.responseCode
            check(status == 200) { "UPnP description returned HTTP $status" }
            check(connection.contentLengthLong < 0 || connection.contentLengthLong <= MAX_XML_BYTES) { "UPnP description exceeds size limit" }
            return String(connection.inputStream.use { readBoundedStream(it, MAX_XML_BYTES) }, Charsets.UTF_8)
        }
        finally { connection.disconnect() }
    }
    private fun escape(value: String) = value.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

    enum class PlaybackAction { PLAY, PAUSE, STOP, REWIND, FAST_FORWARD }

    companion object {
        private const val MAX_XML_BYTES = 262_144

        suspend fun discover(timeoutMillis: Int = 3500): List<DlnaEndpoint> = withContext(Dispatchers.IO) {
            val request = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n".toByteArray()
            val found = linkedMapOf<String, DlnaEndpoint>()
            DatagramSocket().use { socket ->
                socket.soTimeout = 350
                val group = InetAddress.getByName("239.255.255.250")
                socket.send(DatagramPacket(request, request.size, group, 1900))
                val end = System.currentTimeMillis() + timeoutMillis
                while (System.currentTimeMillis() < end) {
                    val buffer = ByteArray(8192); val packet = DatagramPacket(buffer, buffer.size)
                    try { socket.receive(packet) } catch (_: java.net.SocketTimeoutException) { continue }
                    val headers = String(packet.data, 0, packet.length).lineSequence().mapNotNull { line ->
                        val i = line.indexOf(':'); if (i <= 0) null else line.substring(0, i).trim().lowercase() to line.substring(i + 1).trim()
                    }.toMap()
                    val location = headers["location"] ?: continue
                    runCatching {
                        val url = URL(location)
                        if (url.protocol != "http" || !packet.address.isSiteLocalAddress || !url.host.equals(packet.address.hostAddress, ignoreCase = true)) return@runCatching
                        val connection = url.openConnection() as HttpURLConnection
                        connection.connectTimeout = 4000; connection.readTimeout = 4000; connection.instanceFollowRedirects = false
                        val xml = try {
                            val status = connection.responseCode
                            check(status == 200) { "UPnP description returned HTTP $status" }
                            check(connection.contentLengthLong < 0 || connection.contentLengthLong <= MAX_XML_BYTES) { "UPnP description exceeds size limit" }
                            String(connection.inputStream.use { readBoundedStream(it, MAX_XML_BYTES) }, Charsets.UTF_8)
                        } finally { connection.disconnect() }
                        val p = Xml.newPullParser().apply { setInput(xml.reader()) }; var name = "DLNA TV"
                        while (p.eventType != XmlPullParser.END_DOCUMENT) {
                            if (p.eventType == XmlPullParser.START_TAG && p.name.substringAfter(':') == "friendlyName") {
                                name = p.nextText()
                            } else {
                                p.next()
                            }
                        }
                        found[url.host] = DlnaEndpoint(name, url.host, url.toString())
                    }
                }
            }
            found.values.toList()
        }
    }
}

internal fun readBoundedStream(input: java.io.InputStream, maxBytes: Int): ByteArray {
    val output = java.io.ByteArrayOutputStream()
    val buffer = ByteArray(8192)
    while (true) {
        val count = input.read(buffer)
        if (count < 0) break
        require(output.size() + count <= maxBytes) { "UPnP response exceeds size limit" }
        output.write(buffer, 0, count)
    }
    return output.toByteArray()
}
