package com.sdpong.proxiroute.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** WP15: the DNS policy and query question parser. */
class DnsPolicyTest {

    @Test
    fun defaultPolicyForwardsToSystemResolver() {
        val policy = DnsPolicy()
        assertEquals(DnsResolutionMode.SYSTEM, policy.mode)
        assertEquals(DnsDecision.Forward(null), policy.decision("example.com"))
        assertNull(policy.addressing("example.com"))
        assertNull(policy.preferredResolver)
        assertFalse(policy.resolvesRemotely)
    }

    @Test
    fun excludedDomainsMatchExactAndTree() {
        val policy = DnsPolicy(excludedDomains = listOf("example.com", "*.internal.test"))
        assertTrue(policy.isExcluded("example.com"))
        assertTrue(policy.isExcluded("EXAMPLE.COM."))
        assertFalse(policy.isExcluded("www.example.com"))
        assertTrue(policy.isExcluded("a.internal.test"))
        assertFalse(policy.isExcluded("internal.test"))
        assertTrue(DnsPolicy(excludedDomains = listOf("*")).isExcluded("anything.example"))
        assertEquals(DnsDecision.Excluded, policy.decision("example.com"))
        assertEquals(DnsAddressing.ADDRESS, policy.addressing("example.com"))
    }

    @Test
    fun upstreamResolverIsUsedAndInvalidEntriesAreSkipped() {
        val policy = DnsPolicy(
            mode = DnsResolutionMode.REMOTE,
            upstreamResolvers = listOf("not a resolver", "1.1.1.1:5353", "9.9.9.9")
        )
        assertEquals("1.1.1.1:5353", policy.preferredResolver)
        assertEquals(DnsResolver("1.1.1.1", 5353), policy.preferredResolverAddress())
        assertEquals(DnsDecision.Forward(DnsResolver("1.1.1.1", 5353)), policy.decision("example.com"))
    }

    @Test
    fun resolverNormalizationHandlesPortsAndIpv6() {
        assertEquals(DnsResolver("1.1.1.1", 53), DnsPolicy.normalizeResolver(" 1.1.1.1 "))
        assertEquals(DnsResolver("1.1.1.1", 853), DnsPolicy.normalizeResolver("1.1.1.1:853"))
        assertEquals(DnsResolver("2001:db8::1", 53), DnsPolicy.normalizeResolver("2001:db8::1"))
        assertNull(DnsPolicy.normalizeResolver(""))
        assertNull(DnsPolicy.normalizeResolver("1.1.1.1:notaport"))
        assertNull(DnsPolicy.normalizeResolver("1.1.1.1:0"))
    }

    @Test
    fun addressingFollowsModeAndLeakProtection() {
        assertEquals(DnsAddressing.ADDRESS, DnsPolicy(mode = DnsResolutionMode.LOCAL).addressing("example.com"))
        assertEquals(DnsAddressing.HOSTNAME, DnsPolicy(mode = DnsResolutionMode.REMOTE).addressing("example.com"))
        assertEquals(
            DnsAddressing.HOSTNAME,
            DnsPolicy(mode = DnsResolutionMode.LOCAL, leakProtection = true).addressing("example.com")
        )
        assertEquals(
            DnsAddressing.ADDRESS,
            DnsPolicy(leakProtection = true, excludedDomains = listOf("example.com")).addressing("example.com")
        )
    }

    @Test
    fun remoteFallbackReasonExplainsWhy() {
        val remote = DnsPolicy(mode = DnsResolutionMode.REMOTE)
        assertNull(remote.remoteFallbackReason("example.com", false))
        assertNotNull(remote.remoteFallbackReason("example.com", true))
        assertNotNull(remote.remoteFallbackReason(null, false))
        assertNotNull(DnsPolicy().remoteFallbackReason("example.com", false))
    }

    @Test
    fun wireMapRoundTripsAndUnknownFieldsFallBack() {
        val policy = DnsPolicy(
            mode = DnsResolutionMode.REMOTE,
            ipv6 = "disabled",
            excludedDomains = listOf("*.local"),
            upstreamResolvers = listOf("1.1.1.1:53"),
            autoDetectUpstream = false,
            leakProtection = true,
            remoteResolvers = listOf("8.8.8.8"),
            askTheNetworkWhenTheRoadIsDark = true,
            machineResolvers = listOf("192.168.1.1")
        )
        assertEquals(policy, DnsPolicy.fromMap(policy.toMap()))
        val partial = DnsPolicy.fromMap(mapOf("mode" to "unknown", "unknownField" to 1))
        assertEquals(DnsPolicy(), partial)
    }

    @Test
    fun dnsQuestionNameIsReadFromAQuery() {
        val name = "Example.COM"
        val labels = name.split('.').flatMap { label ->
            listOf(label.length.toByte()) + label.toByteArray(Charsets.US_ASCII).toList()
        }
        val header = byteArrayOf(0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0)
        val payload = header + labels.toByteArray() + byteArrayOf(0x00, 0x00, 0x01, 0x00, 0x01)
        assertEquals("example.com", DnsQuery.questionName(payload))
        assertNull(DnsQuery.questionName(byteArrayOf(1, 2, 3)))
        assertNull(DnsQuery.questionName(header + byteArrayOf(0x00)))
        // a compression pointer in the question is refused rather than guessed
        val compressed = header + byteArrayOf(0xC0.toByte(), 0x0C, 0x00, 0x01, 0x00, 0x01)
        assertNull(DnsQuery.questionName(compressed))
    }
}
