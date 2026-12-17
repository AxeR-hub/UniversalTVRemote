package com.universaltvremote.android

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.net.InetSocketAddress
import java.net.Socket

/** Local IPv4 TCP probe matching the bounded subset of iOS SubnetProbe.
 * It reads only the active Wi-Fi DHCP subnet and caps large networks to 1022 hosts. */
class SubnetProbe(context: Context) {
    private val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val connectivity = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    suspend fun scan(timeoutMillis: Long = 8_000): List<TvEndpoint> = withContext(Dispatchers.IO) {
        val subnet = currentSubnet() ?: return@withContext emptyList()
        val hosts = subnet.hosts
        val limiter = Semaphore(48)
        withTimeoutOrNull(timeoutMillis) {
            coroutineScope {
                hosts.map { host -> async(Dispatchers.IO) {
                    val ports = PORTS.map { candidate -> async(Dispatchers.IO) {
                        limiter.withPermit { if (probe(host, candidate.port)) candidate else null }
                    } }.awaitAll().filterNotNull()
                    val chosen = PORTS.firstOrNull { candidate -> ports.any { it.port == candidate.port } } ?: return@async null
                    TvEndpoint("TV $host", host, chosen.port, chosen.protocol)
                } }.awaitAll().filterNotNull()
            }
        } ?: emptyList()
    }

    private fun probe(host: String, port: Int): Boolean = runCatching {
        Socket().use { it.connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS) }
        true
    }.getOrDefault(false)

    private data class Candidate(val port: Int, val protocol: TvProtocol)
    private data class Subnet(val hosts: List<String>)

    private fun currentSubnet(): Subnet? = runCatching {
        val active = connectivity.activeNetwork ?: return null
        val capabilities = connectivity.getNetworkCapabilities(active) ?: return null
        if (!capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return null
        @Suppress("DEPRECATION")
        val dhcp = wifi.dhcpInfo ?: return null
        val ip = Integer.reverseBytes(dhcp.ipAddress).toLong() and 0xFFFF_FFFFL
        val mask = Integer.reverseBytes(dhcp.netmask).toLong() and 0xFFFF_FFFFL
        candidateHosts(ipv4(ip), ipv4(mask))?.let(::Subnet)
    }.getOrNull()

    companion object {
        const val CONNECT_TIMEOUT_MS = 450
        /** RFC1918, IPv4 link-local, and carrier-grade NAT only. */
        internal fun isAllowedAddress(address: String): Boolean = parseIpv4(address)?.let(::isAllowedAddress) ?: false

        /** Pure host-range builder, exposed internally so tests can prove public ranges are excluded. */
        internal fun candidateHosts(address: String, netmask: String): List<String>? {
            val ip = parseIpv4(address) ?: return null
            val mask = parseIpv4(netmask) ?: return null
            return buildHosts(ip, mask)
        }

        private fun buildHosts(ip: Long, mask: Long): List<String>? {
            if (ip == 0L || mask == 0L || !isContiguousMaskStatic(mask) || !isAllowedAddress(ip)) return null
            val prefix = java.lang.Long.bitCount(mask)
            if (prefix > 30) return null
            val network = ip and mask
            val broadcast = network or (mask xor 0xFFFF_FFFFL)
            val first = network + 1; val last = broadcast - 1
            if (first > last) return null
            val count = last - first + 1
            val start = if (count > 1022) maxOf(first, ip - 511) else first
            val end = if (count > 1022) minOf(last, start + 1021) else last
            return (start..end).filter { it != ip && isAllowedAddress(it) }.map { value ->
                listOf(24,16,8,0).joinToString(".") { ((value shr it) and 255).toString() }
            }
        }

        private fun parseIpv4(value: String): Long? {
            val parts = value.split('.')
            if (parts.size != 4) return null
            var result = 0L
            for (part in parts) {
                val octet = part.toIntOrNull() ?: return null
                if (octet !in 0..255) return null
                result = (result shl 8) or octet.toLong()
            }
            return result
        }

        private fun isAllowedAddress(ip: Long): Boolean {
            val a = ((ip shr 24) and 255).toInt(); val b = ((ip shr 16) and 255).toInt()
            return a == 10 || (a == 172 && b in 16..31) || (a == 192 && b == 168) ||
                (a == 169 && b == 254) || (a == 100 && b in 64..127)
        }

        private fun isContiguousMaskStatic(mask: Long): Boolean {
            val inverse = mask xor 0xFFFF_FFFFL
            return (inverse and (inverse + 1)) == 0L
        }

        private fun ipv4(value: Long) = listOf(24,16,8,0).joinToString(".") { ((value shr it) and 255).toString() }

        private val PORTS = listOf(
            Candidate(6466, TvProtocol.ANDROID_V2),
            // 6467 is the Android TV Remote v2 pairing endpoint. It cannot reliably
            // distinguish v1 from v2 without the mDNS service advertisement.
            Candidate(6467, TvProtocol.ANDROID_V2),
            Candidate(3001, TvProtocol.WEBOS),
            Candidate(8002, TvProtocol.TIZEN)
        )
    }
}
