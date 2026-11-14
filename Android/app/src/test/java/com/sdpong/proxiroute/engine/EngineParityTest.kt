package com.sdpong.proxiroute.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The engine of this app and the engine of the macOS app, side by side.
 *
 * The rules of the traffic of the machine and the rules of the traffic of
 * the network are read by two programs in two languages. A rule that the
 * two read differently means two things, and the person who wrote it has no
 * way of finding out which one is used.
 *
 * So the two are run over the same hundred and seventy cases and their
 * answers are compared word for word. The answers of the macOS version are
 * in the file next to this one: they were produced by the swift code itself,
 * not by a person reading it.
 */
class EngineParityTest {

    private fun show(target: FlowTarget?): String {
        if (target == null) return "nil"
        return "name=${target.name ?: "nil"}|addr=${target.address ?: "nil"}|" +
            "aliases=${target.aliases.joinToString(",")}|port=${target.port}|" +
            "proto=${target.transport.name}|cand=${target.hostCandidates.joinToString(",")}|" +
            "proxy=${target.proxyHost}|direct=${target.directHost}|text=${target.text}"
    }

    private fun show(decision: RuleDecision): String {
        val upstream = when (val up = decision.upstream) {
            RuleUpstream.Direct -> "direct"
            RuleUpstream.Blocked -> "blocked"
            is RuleUpstream.Proxy -> "proxy:${up.endpoint.id}"
            is RuleUpstream.Chain -> "chain:${up.hops.joinToString(",") { it.id }}"
        }
        return "up=$upstream|name=${decision.upstream.proxyName}|" +
            "action=${decision.action ?: "nil"}|note=${decision.note ?: "nil"}"
    }

    /** Every answer the engine gives, in the order the cases are written. */
    private fun answers(): List<String> {
        val out = mutableListOf<String>()

        val hostCases = listOf(
            "*.example.com" to "example.com",
            "*.example.com" to "www.example.com",
            "*.example.com" to "a.b.example.com",
            "*.example.com" to "notexample.com",
            "*.example.com" to "examplexcom",
            "*.example.com" to "example.com.evil.net",
            "example.com" to "example.com",
            "example.com" to "EXAMPLE.COM",
            "example.com" to "www.example.com",
            "1.2.3.*" to "1.2.3.4",
            "1.2.3.*" to "1.2.4.4",
            "*" to "anything",
            "*" to "",
            "" to "x",
            "  example.com  " to "example.com",
            "www.*.com" to "www.example.com",
            "www.*.com" to "www.a.b.com",
            "*.example.com" to "EXAMPLE.COM"
        )
        for ((pattern, host) in hostCases) {
            out.add("host|$pattern|$host|${EngineRule.host(pattern, host)}")
        }

        val portCases = listOf(
            "80" to 80, "80" to 81, "8000-9000" to 8500, "8000-9000" to 7999,
            "8000-9000" to 9000, "8000-9000" to 9001, "*" to 1, "" to 1,
            "abc" to 1, "-" to 1, "80-" to 80, "-80" to 80, "0" to 0
        )
        for ((pattern, port) in portCases) {
            out.add("port|$pattern|$port|${EngineRule.port(pattern, port)}")
        }

        val hostPortCases = listOf(
            "example.com:443", "1.2.3.4:80", "[2001:db8::1]:443", "[2001:db8::1]",
            "example.com", "example.com:0", "example.com:65536", "example.com:65535",
            ":80", "  example.com:443  ", "example.com:443:99", "", "example.com:abc"
        )
        for (text in hostPortCases) {
            out.add("hp|$text|${show(FlowTarget.parse(hostPort = text))}")
        }

        val urlCases = listOf(
            "http://example.com/path", "https://example.com/path", "http://example.com:8080/path",
            "https://example.com:8080/path", "example.com/path", "example.com", "https://1.2.3.4/",
            "http://[2001:db8::1]:8080/", "HTTP://Example.COM/", "https://example.com:443/x"
        )
        for (text in urlCases) {
            out.add("url|$text|${show(FlowTarget.parseUrl(url = text))}")
        }

        val addressCases = listOf(
            "1.2.3.4", "255.255.255.255", "256.1.1.1", "1.2.3", "1.2.3.4.5", "example.com",
            "", "::1", "1.2.3.4.", "0.0.0.0", "1.2.3.4a", "01.02.03.04"
        )
        for (text in addressCases) {
            out.add("addr|$text|${ProxyRuleEngine.looksLikeAddress(text)}")
        }

        val p1 = ProxyEndpoint(id = "p1", name = "Proxy One", type = "socks5", host = "127.0.0.1", port = 1080)
        val p2 = ProxyEndpoint(id = "p2", name = "", type = "http", host = "127.0.0.2", port = 8080)
        val p3 = ProxyEndpoint(id = "p3", name = "Dead", type = "", host = "127.0.0.3", port = 9090)
        val p4 = ProxyEndpoint(id = "p4", name = "Weird", type = "vmess", host = "127.0.0.4", port = 9091)
        val proxies = listOf(p1, p2, p3, p4)

        val chains = mapOf(
            "c1" to listOf("p1", "p2"),
            "empty" to emptyList(),
            "missing" to listOf("pX"),
            "dup" to listOf("p1", "p1"),
            "bad" to listOf("p2", "p1")
        )

        val rules = listOf(
            EngineRule(action = "BLOCK", hosts = listOf("*.ads.example.com")),
            EngineRule(action = "DIRECT"),
            EngineRule(action = "p1"),
            EngineRule(action = "chain:c1"),
            EngineRule(action = "chain:empty"),
            EngineRule(action = "chain:missing"),
            EngineRule(action = "chain:dup"),
            EngineRule(action = "chain:bad"),
            EngineRule(action = "pX"),
            EngineRule(action = "DIRECT", enabled = false),
            EngineRule(action = "DIRECT", ports = listOf("8000-9000")),
            EngineRule(action = "BLOCK", protocolMode = "UDP"),
            EngineRule(action = "DIRECT", protocolMode = "TCP"),
            EngineRule(action = "chain:c1", protocolMode = "UDP")
        )

        val targets = listOf(
            FlowTarget(host = "www.ads.example.com", port = 443),
            FlowTarget(host = "example.com", port = 443),
            FlowTarget(host = "example.com", port = 8080),
            FlowTarget(host = "example.com", port = 443, transport = FlowProtocol.UDP),
            FlowTarget(
                name = "example.com",
                address = "1.2.3.4",
                aliases = listOf("alias.example.com"),
                port = 443
            ),
            FlowTarget(host = "ads.example.com", port = 443)
        )

        for ((targetIndex, target) in targets.withIndex()) {
            for ((ruleIndex, rule) in rules.withIndex()) {
                val decision = ProxyRuleEngine.decide(
                    rules = listOf(rule),
                    target = target,
                    proxies = proxies,
                    chains = chains
                )
                out.add("decide|$targetIndex|$ruleIndex|${show(decision)}")
            }
            val all = ProxyRuleEngine.decide(
                rules = rules, target = target, proxies = proxies, chains = chains
            )
            out.add("decideAll|$targetIndex|${show(all)}")
        }

        val hopSets = listOf(
            emptyList(), listOf(p1), listOf(p2), listOf(p2, p1), listOf(p1, p2),
            listOf(p1, p1), listOf(p3), listOf(p4), listOf(p1, p2, p1)
        )
        for ((index, hops) in hopSets.withIndex()) {
            out.add("problems|$index|${ProxyRuleEngine.chainProblems(hops).joinToString(";")}")
        }

        out.add("chainId|${ProxyRuleEngine.chainId(from = "chain:c1") ?: "nil"}")
        out.add("chainId|${ProxyRuleEngine.chainId(from = "chain:") ?: "nil"}")
        out.add("chainId|${ProxyRuleEngine.chainId(from = "p1") ?: "nil"}")
        out.add("chainId|${ProxyRuleEngine.chainId(from = "chain:") ?: "nil"}")
        out.add("proxyName|${RuleUpstream.Direct.proxyName}|${RuleUpstream.Blocked.proxyName}")
        out.add("proxyName|${RuleUpstream.Proxy(p1).proxyName}|${RuleUpstream.Proxy(p2).proxyName}")
        out.add("proxyName|${RuleUpstream.Chain(listOf(p1, p2)).proxyName}")
        out.add("prefix|${ProxyRuleEngine.chainActionPrefix}")

        return out
    }

    @Test
    fun theEngineOfThisAppSaysWhatTheEngineOfTheMacOsAppSays() {
        val reference = javaClass.getResourceAsStream("/engine-swift-reference.txt")
            ?.bufferedReader()
            ?.readLines()
            ?: throw IllegalStateException("找不到 macOS 引擎的答案")

        val mine = answers()
        assertEquals("用例的条数不一样", reference.size, mine.size)
        for (index in reference.indices) {
            assertEquals(
                "第 ${index + 1} 条不一样",
                reference[index],
                mine[index]
            )
        }
    }

    @Test
    fun theAnswersAreNotEmpty() {
        assertTrue(answers().size > 150)
    }
}
