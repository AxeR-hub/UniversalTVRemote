package com.universaltvremote.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SubnetProbeTest {
    @Test
    fun enumeratesOnlyUsableHostsInPrivateSubnet() {
        val hosts = SubnetProbe.candidateHosts("192.168.4.12", "255.255.255.0")

        assertNotNull(hosts)
        assertEquals(253, hosts!!.size)
        assertFalse("192.168.4.0" in hosts)
        assertFalse("192.168.4.12" in hosts)
        assertFalse("192.168.4.255" in hosts)
        assertTrue("192.168.4.1" in hosts)
        assertTrue("192.168.4.254" in hosts)
    }

    @Test
    fun skipsPublicAndInvalidSubnets() {
        assertNull(SubnetProbe.candidateHosts("8.8.8.8", "255.255.255.0"))
        assertNull(SubnetProbe.candidateHosts("192.168.1.8", "255.0.255.0"))
        assertNull(SubnetProbe.candidateHosts("192.168.1.8", "not-a-mask"))
    }

    @Test
    fun capsLargePrivateSubnetsAndFiltersOutPublicHosts() {
        val hosts = SubnetProbe.candidateHosts("192.168.1.10", "128.0.0.0")

        assertNotNull(hosts)
        assertTrue(hosts!!.size <= 1022)
        assertTrue(hosts.all { SubnetProbe.isAllowedAddress(it) })
        assertTrue(hosts.all { it.startsWith("192.168.") })
    }

    @Test
    fun permitsPrivateLinkLocalAndCarrierNatAddresses() {
        assertTrue(SubnetProbe.isAllowedAddress("10.0.0.1"))
        assertTrue(SubnetProbe.isAllowedAddress("172.31.0.1"))
        assertTrue(SubnetProbe.isAllowedAddress("192.168.0.1"))
        assertTrue(SubnetProbe.isAllowedAddress("169.254.1.1"))
        assertTrue(SubnetProbe.isAllowedAddress("100.64.0.1"))
        assertFalse(SubnetProbe.isAllowedAddress("8.8.8.8"))
    }
}
