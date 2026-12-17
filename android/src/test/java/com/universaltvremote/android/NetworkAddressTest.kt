package com.universaltvremote.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NetworkAddressTest {
    @Test
    fun manualAddressAcceptsIpv4AndIpv6Literals() {
        assertTrue(isNumericIpLiteral("192.168.1.20"))
        assertTrue(isNumericIpLiteral("2001:db8::20"))
    }

    @Test
    fun manualAddressRejectsHostnamesInvalidOctetsAndZones() {
        assertFalse(isNumericIpLiteral("tv.local"))
        assertFalse(isNumericIpLiteral("192.168.1.999"))
        assertFalse(isNumericIpLiteral("fe80::1%wlan0"))
    }

    @Test
    fun urlAuthorityEncodesIpv6AndZoneIdentifiers() {
        assertEquals("[2001:db8::20]", hostAuthority("2001:db8::20"))
        assertEquals("[fe80::20%25wlan0]", hostAuthority("fe80::20%wlan0"))
        assertEquals("192.168.1.20", hostAuthority("192.168.1.20"))
    }

    @Test
    fun normalizesPointerSocketHostForComparison() {
        assertEquals(normalizedHost("[fe80::20%wlan0]"), normalizedHost("fe80::20%25wlan0"))
    }
}
