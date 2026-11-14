package com.sdpong.proxiroute.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The rules of the engine.
 *
 * The expectations here were not written by looking at the Kotlin: they
 * were taken from the macOS version, which is the version that decides the
 * same rules for the traffic of the network. The two were run side by side
 * over a hundred and seventy cases and gave the same answer on every one
 * of them; this file is the part of that comparison worth keeping.
 */
class ProxyRuleEngineTest {

    private val proxies = listOf(
        ProxyEndpoint(id = "p1", name = "Proxy One", type = "socks5", host = "127.0.0.1", port = 1080),
        ProxyEndpoint(id = "p2", name = "", type = "http", host = "127.0.0.2", port = 8080)
    )

    private val chains = mapOf(
        "c1" to listOf("p1", "p2"),
        "empty" to emptyList(),
        "missing" to listOf("p1", "nope"),
        "dup" to listOf("p1", "p1"),
        "bad" to listOf("p2", "p1")
    )

    // the writing of a host

    @Test
    fun theTopDomainIsPartOfTheTree() {
        // "*.example.com" is how the rules of the other programs are
        // written, and a tree has one top
        assertTrue(EngineRule.host("*.example.com", "example.com"))
        assertTrue(EngineRule.host("*.example.com", "www.example.com"))
        assertTrue(EngineRule.host("*.example.com", "a.b.example.com"))
        assertFalse(EngineRule.host("*.example.com", "notexample.com"))
        assertFalse(EngineRule.host("*.example.com", "example.com.evil.net"))
    }

    @Test
    fun aHostIsEitherEqualOrAPattern() {
        assertTrue(EngineRule.host("example.com", "example.com"))
        assertTrue(EngineRule.host("example.com", "EXAMPLE.COM"))
        assertFalse(EngineRule.host("example.com", "www.example.com"))
        assertTrue(EngineRule.host("1.2.3.*", "1.2.3.4"))
        assertFalse(EngineRule.host("1.2.3.*", "1.2.4.4"))
        assertTrue(EngineRule.host("*", "anything"))
    }

    // the writing of a port

    @Test
    fun aPortIsOneNumberOrARange() {
        assertTrue(EngineRule.port("80", 80))
        assertFalse(EngineRule.port("80", 8080))
        assertTrue(EngineRule.port("8000-9000", 8080))
        assertFalse(EngineRule.port("8000-9000", 7999))
        assertTrue(EngineRule.port("*", 1))
        assertTrue(EngineRule.port("", 1))
    }

    // what a text is

    @Test
    fun anAddressIsNotAName() {
        assertTrue(ProxyRuleEngine.looksLikeAddress("1.2.3.4"))
        assertFalse(ProxyRuleEngine.looksLikeAddress("1.2.3.256"))
        assertFalse(ProxyRuleEngine.looksLikeAddress("example.com"))
        assertTrue(ProxyRuleEngine.looksLikeAddress("::1"))
    }

    @Test
    fun aHostAndAPortAreRead() {
        val target = FlowTarget.parse("example.com:443")
        assertEquals("example.com", target?.name)
        assertEquals(443, target?.port)
        assertNull(FlowTarget.parse("example.com"))
        assertNull(FlowTarget.parse("example.com:0"))
        // an ipv6 literal is an address, not a name
        val bracket = FlowTarget.parse("[::1]:8080")
        assertEquals("::1", bracket?.address)
        assertEquals(8080, bracket?.port)
    }

    @Test
    fun anUrlIsRead() {
        assertEquals(443, FlowTarget.parseUrl("https://example.com/x")?.port)
        assertEquals(80, FlowTarget.parseUrl("http://example.com/x")?.port)
        assertEquals("example.com", FlowTarget.parseUrl("https://example.com/x")?.name)
    }

    // the decision

    @Test
    fun theFirstRuleThatSpeaksAboutTheFlowDecides() {
        val rules = listOf(
            EngineRule(action = "BLOCK", hosts = listOf("ads.example.com")),
            EngineRule(action = "DIRECT", hosts = listOf("*.example.com")),
            EngineRule(action = "p1")
        )
        val blocked = ProxyRuleEngine.decide(
            rules, FlowTarget(name = "ads.example.com", port = 443), proxies, chains
        )
        assertTrue(blocked.upstream is RuleUpstream.Blocked)

        val direct = ProxyRuleEngine.decide(
            rules, FlowTarget(name = "www.example.com", port = 443), proxies, chains
        )
        assertTrue(direct.upstream is RuleUpstream.Direct)

        val proxied = ProxyRuleEngine.decide(
            rules, FlowTarget(name = "somewhere.else", port = 443), proxies, chains
        )
        assertTrue(proxied.upstream is RuleUpstream.Proxy)
    }

    @Test
    fun aRuleThatIsTurnedOffDoesNotSpeak() {
        val rules = listOf(EngineRule(action = "BLOCK", enabled = false))
        val decision = ProxyRuleEngine.decide(
            rules, FlowTarget(name = "example.com", port = 443), proxies, chains
        )
        assertTrue(decision.upstream is RuleUpstream.Direct)
    }

    @Test
    fun aRuleIsAboutOneProtocolOrTheOther() {
        val rules = listOf(EngineRule(action = "BLOCK", protocolMode = "UDP"))
        val tcp = ProxyRuleEngine.decide(
            rules, FlowTarget(name = "example.com", port = 443, transport = FlowProtocol.TCP),
            proxies, chains
        )
        assertTrue(tcp.upstream is RuleUpstream.Direct)
        val udp = ProxyRuleEngine.decide(
            rules, FlowTarget(name = "example.com", port = 53, transport = FlowProtocol.UDP),
            proxies, chains
        )
        assertTrue(udp.upstream is RuleUpstream.Blocked)
    }

    @Test
    fun aProxyThatIsNotInTheListIsSaidOutLoud() {
        val rules = listOf(EngineRule(action = "pX"))
        val decision = ProxyRuleEngine.decide(
            rules, FlowTarget(name = "example.com", port = 443), proxies, chains
        )
        assertTrue(decision.upstream is RuleUpstream.Direct)
        assertEquals(
            "The proxy pX is not in the list, the traffic goes straight out",
            decision.note
        )
    }

    // the chains

    @Test
    fun aChainThatCannotWorkGoesStraightOutWithAReason() {
        val empty = ProxyRuleEngine.decide(
            listOf(EngineRule(action = "chain:empty")),
            FlowTarget(name = "example.com", port = 443), proxies, chains
        )
        assertTrue(empty.upstream is RuleUpstream.Direct)
        assertTrue(empty.note!!.contains("has no proxy in it"))

        val missing = ProxyRuleEngine.decide(
            listOf(EngineRule(action = "chain:missing")),
            FlowTarget(name = "example.com", port = 443), proxies, chains
        )
        assertTrue(missing.upstream is RuleUpstream.Direct)
        assertTrue(missing.note!!.contains("is not in the list"))

        val bad = ProxyRuleEngine.decide(
            listOf(EngineRule(action = "chain:bad")),
            FlowTarget(name = "example.com", port = 443), proxies, chains
        )
        assertTrue(bad.upstream is RuleUpstream.Direct)
        assertTrue(bad.note!!.contains("only the last proxy of a chain may be one"))
    }

    @Test
    fun anHttpProxyMayOnlyBeTheLastHop() {
        val problems = ProxyRuleEngine.chainProblems(listOf(proxies[1], proxies[0]))
        assertTrue(problems.any { it.contains("only the last proxy of a chain may be one") })
        val fine = ProxyRuleEngine.chainProblems(listOf(proxies[0], proxies[1]))
        assertTrue(fine.isEmpty())
    }

    @Test
    fun theSameProxyMayNotBeUsedTwiceInARow() {
        val problems = ProxyRuleEngine.chainProblems(listOf(proxies[0], proxies[0]))
        assertTrue(problems.any { it.contains("the same proxy is used twice in a row") })
    }

    @Test
    fun aDatagramCannotWalkAChain() {
        val decision = ProxyRuleEngine.decide(
            listOf(EngineRule(action = "chain:c1")),
            FlowTarget(name = "example.com", port = 53, transport = FlowProtocol.UDP),
            proxies, chains
        )
        assertTrue(decision.upstream is RuleUpstream.Direct)
        assertEquals(
            "UDP cannot walk a chain, the traffic goes straight out",
            decision.note
        )
    }

    // the rules that name a program

    @Test
    fun aRuleThatNamesAProgramOnlySpeaksAboutIt() {
        val rules = listOf(
            EngineRule(action = "BLOCK", packages = listOf("com.example.tracker"))
        )
        val mine = ProxyRuleEngine.decide(
            rules,
            FlowTarget(name = "ads.example.com", port = 443, owner = FlowOwner(1000, listOf("com.example.tracker"))),
            proxies, chains
        )
        assertTrue(mine.upstream is RuleUpstream.Blocked)

        val other = ProxyRuleEngine.decide(
            rules,
            FlowTarget(name = "ads.example.com", port = 443, owner = FlowOwner(1001, listOf("com.example.browser"))),
            proxies, chains
        )
        assertTrue(other.upstream is RuleUpstream.Direct)
    }

    @Test
    fun aRuleThatNamesAProgramSaysNothingAboutATrafficItCannotName() {
        val rules = listOf(EngineRule(action = "BLOCK", packages = listOf("com.example.tracker")))
        val unknown = ProxyRuleEngine.decide(
            rules, FlowTarget(name = "ads.example.com", port = 443, owner = null), proxies, chains
        )
        assertTrue(unknown.upstream is RuleUpstream.Direct)
    }

    @Test
    fun aRuleThatNamesAProgramCanBeWrittenWithAStar() {
        val rules = listOf(EngineRule(action = "BLOCK", packages = listOf("com.example.*")))
        val mine = ProxyRuleEngine.decide(
            rules,
            FlowTarget(name = "ads.example.com", port = 443, owner = FlowOwner(1000, listOf("com.example.tracker"))),
            proxies, chains
        )
        assertTrue(mine.upstream is RuleUpstream.Blocked)
    }

    @Test
    fun aRuleThatNamesAUidSpeaksAboutThatUid() {
        val rules = listOf(EngineRule(action = "BLOCK", uids = listOf(1000)))
        val mine = ProxyRuleEngine.decide(
            rules,
            FlowTarget(name = "ads.example.com", port = 443, owner = FlowOwner(1000, listOf("com.example.tracker"))),
            proxies, chains
        )
        assertTrue(mine.upstream is RuleUpstream.Blocked)
        val other = ProxyRuleEngine.decide(
            rules,
            FlowTarget(name = "ads.example.com", port = 443, owner = FlowOwner(1001, listOf("com.example.browser"))),
            proxies, chains
        )
        assertTrue(other.upstream is RuleUpstream.Direct)
    }
}
