package com.sdpong.proxiroute.profile

import com.sdpong.proxiroute.core.GatewayConfig
import com.sdpong.proxiroute.engine.DnsPolicy
import com.sdpong.proxiroute.engine.DnsResolutionMode
import com.sdpong.proxiroute.engine.EngineRule
import com.sdpong.proxiroute.engine.ProxyEndpoint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** WP15: desktop profile interop through the schemaVersion 2 document. */
class ProfileExchangeTest {

    private fun resource(name: String): String =
        checkNotNull(javaClass.classLoader?.getResourceAsStream(name)) { "missing $name" }
            .bufferedReader(Charsets.UTF_8).use { it.readText() }

    @Test
    fun v2DocumentDecodesAndRoundTrips() {
        val doc = ProfileExchange.decode(resource("profile-v2-macos.json"))
        assertEquals(2, doc.schemaVersion)
        assertEquals("work-profile", doc.name)
        assertEquals(1, doc.proxyConfigs.size)
        val proxy = doc.proxyConfigs[0]
        assertEquals("p1", proxy.id)
        assertEquals("socks5", proxy.type)
        assertEquals("proxy.example.com", proxy.host)
        assertEquals(1080, proxy.port)
        assertEquals("alice", proxy.username)
        assertEquals("proxyPassword.p1.cred", proxy.credentialRef?.get("account"))
        assertNotNull(proxy.tls)
        assertNull(proxy.legacyPassword)
        assertEquals("kept", proxy.extras["customField"])

        assertEquals(1, doc.proxyRules.size)
        val rule = doc.proxyRules[0]
        assertEquals("r1", rule.id)
        assertEquals("com.example.app,com.example.tool", rule.processNames)
        assertEquals("example.com,*.example.org", rule.targetHosts)
        assertEquals("TCP", rule.protocol)
        assertEquals("p1", rule.action)
        assertEquals("en0", rule.outboundInterface)
        assertEquals("synthetic", rule.comment)
        assertNotNull(rule.clientMatch)
        assertEquals(42L, rule.extras["ruleExtra"])

        assertEquals(1, doc.proxyChains.size)
        assertEquals(listOf("p1"), doc.proxyChains[0].proxies)
        assertEquals("failover", doc.proxyChains[0].policy?.get("strategy"))
        assertTrue(doc.dnsEnabled)
        assertFalse(doc.trafficLoggingEnabled)
        assertTrue(doc.closeToMenuBar)
        assertEquals("keep-me", doc.extras["docExtra"])

        val encoded = ProfileExchange.encode(doc)
        assertFalse(encoded.contains("password"))
        val again = ProfileExchange.decode(encoded)
        assertEquals(doc, again)
    }

    @Test
    fun legacyMacProfileIsReadAndPasswordIsNeverExported() {
        val doc = ProfileExchange.decode(resource("profile-legacy-macos.json"))
        assertEquals("legacy", doc.name)
        val proxy = doc.proxyConfigs[0]
        assertEquals("http", proxy.type)
        assertEquals(8080, proxy.port)
        assertEquals("synthetic-secret", proxy.legacyPassword)
        assertFalse(proxy.sendDomain)
        val rule = doc.proxyRules[0]
        assertEquals("local-1", rule.id)
        assertEquals("UDP", rule.protocol)
        assertFalse(rule.enabled)
        assertEquals(listOf("p1"), doc.proxyChains[0].proxies)
        val encoded = ProfileExchange.encode(doc)
        assertFalse(encoded.contains("synthetic-secret"))
        assertFalse(encoded.contains("\"password\""))
        assertEquals(2, ProfileExchange.decode(encoded).schemaVersion)
    }

    @Test
    fun windowsPascalCaseProfileIsRead() {
        val doc = ProfileExchange.decode(resource("profile-windows-pascalcase.json"))
        assertEquals("windows-profile", doc.name)
        val proxy = doc.proxyConfigs[0]
        assertEquals("socks5", proxy.type)
        assertEquals(1081, proxy.port)
        assertFalse(proxy.sendDomain)
        assertTrue(proxy.sendAppId)
        val rule = doc.proxyRules[0]
        assertEquals("com.example.win", rule.processNames)
        assertEquals("example.org", rule.targetHosts)
        assertEquals("8443", rule.targetPorts)
        // action PROXY is mapped to the proxy it named
        assertEquals("p1", rule.action)
        assertEquals(listOf("p1"), doc.proxyChains[0].proxies)
    }

    @Test
    fun gatewayConfigRoundTripsThroughV2AndResolvesCredentials() {
        val config = GatewayConfig(
            rules = listOf(EngineRule(action = "p1", hosts = listOf("example.com"), ports = listOf("443"), packages = listOf("com.example.app"), protocolMode = "TCP")),
            proxies = listOf(ProxyEndpoint(id = "p1", name = "Office", type = "socks5", host = "proxy.example.com", port = 1080, username = "alice")),
            chains = mapOf("c1" to listOf("p1")),
            dnsPolicy = DnsPolicy(
                mode = DnsResolutionMode.REMOTE,
                excludedDomains = listOf("*.local"),
                upstreamResolvers = listOf("1.1.1.1:53"),
                leakProtection = true
            )
        )
        val doc = ProfileExchange.fromGateway("android-gateway", config)
        assertEquals(2, doc.schemaVersion)
        val encoded = ProfileExchange.encode(doc)
        assertFalse(encoded.contains("password"))
        val back = ProfileExchange.toGatewayConfig(ProfileExchange.decode(encoded))
        assertEquals(config.proxies.map { it.copy(password = null) }, back.proxies)
        assertEquals(config.rules, back.rules)
        assertEquals(config.chains, back.chains)
        assertEquals(config.dnsPolicy, back.dnsPolicy)

        val legacy = ProfileExchange.decode(resource("profile-legacy-macos.json"))
        val imported = ProfileExchange.toGatewayConfig(legacy)
        assertEquals("synthetic-secret", imported.proxies[0].password)

        val withRef = ProfileExchange.decode(resource("profile-v2-macos.json"))
        val resolved = ProfileExchange.toGatewayConfig(withRef, mapOf("proxyPassword.p1.cred" to "from-store"))
        assertEquals("from-store", resolved.proxies[0].password)
    }

    @Test
    fun malformedOrFutureProfilesAreRefused() {
        try {
            ProfileExchange.decode("not json")
            fail("a malformed profile must be refused")
        } catch (expected: ProfileFormatException) {
            assertTrue(expected.message!!.contains("not valid JSON"))
        }
        try {
            ProfileExchange.decode("""{"schemaVersion":99,"name":"future"}""")
            fail("a future schema version must be refused")
        } catch (expected: ProfileFormatException) {
            assertTrue(expected.message!!.contains("99"))
        }
        try {
            ProfileExchange.decode("[]")
            fail("a JSON array is not a profile")
        } catch (expected: ProfileFormatException) {
            assertTrue(expected.message!!.isNotEmpty())
        }
    }

    @Test
    fun miniJsonEscapesAndParsesStrings() {
        val value = mapOf("text" to "quote \" back \\ newline \n tab \t", "list" to listOf(1L, true, null))
        val encoded = MiniJson.write(value, pretty = false)
        assertEquals(value, MiniJson.parse(encoded))
    }
}
