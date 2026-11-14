package com.sdpong.proxiroute.engine

// 规则引擎：给流量定路。
//
// 隧道接管的流量背后站着的是能点出名字的程序，所以这边一条带程序的
// 规则是成立的：它只管它点名的那些程序的流量。macOS 那边的网关模式
// 正好相反——那里的流量来自别的机器，背后没有程序可认，带程序的规则
// 会被跳过。
//
// 引擎自己写成一块，不带 App 里的任何东西，因为数据面读规则的方式
// 必须和界面一致：两边读出两种意思的同一条规则，写规则的人没有
// 任何办法查出用的是哪一种。
//
// 这里定四件事，各种模式下都一样：
//
//   - 带程序的规则只管它点名的那些程序的流量，不带的谁家的流量都管；
//   - 一条规则要么谈这个协议要么谈那个协议，谈 TCP 的规则不管 UDP 的流；
//   - 规则点了链的时候，链要么被走一遍，要么流量直连出去并说明原因；
//   - 规则点了主机的时候，有名字就用名字比，没有名字就用地址比。

/**
 * 规则，各种模式都用同一种方式读。
 */
object ProxyRuleEngine {

    /**
     * 规则指向一条链时用的前缀。App 写链用的是同一个前缀
     * （ProxyChain.actionPrefix）。
     */
    const val chainActionPrefix = "chain:"

    /** 规则指向一条链的时候，那条链的 id。 */
    fun chainId(from: String): String? {
        if (!from.startsWith(chainActionPrefix)) return null
        val id = from.substring(chainActionPrefix.length)
        return if (id.isEmpty()) null else id
    }

    /**
     * 一条流从哪儿出去，按规则说了算。
     *
     * 规则按它们排的顺序读，第一条谈得上这条流的规则说了算。谈不上的
     * 规则就是谈不上，下一条还有机会。
     */
    fun decide(
        rules: List<EngineRule>,
        target: FlowTarget,
        proxies: List<ProxyEndpoint>,
        chains: Map<String, List<String>>
    ): RuleDecision {
        for (rule in rules) {
            if (!rule.enabled) continue
            // 带程序的规则只管它点名的那些程序的流量，这个判断在规则里
            if (!rule.speaksAbout(target)) continue

            val action = rule.action
            if (action == "DIRECT") {
                return RuleDecision(upstream = RuleUpstream.Direct, action = action)
            }
            if (action == "BLOCK") {
                return RuleDecision(upstream = RuleUpstream.Blocked, action = action)
            }
            val chain = chainId(from = action)
            if (chain != null) {
                return decideChain(
                    chainId = chain,
                    action = action,
                    target = target,
                    proxies = proxies,
                    chains = chains
                )
            }
            val endpoint = proxies.firstOrNull { it.id == action }
            if (endpoint != null) {
                return RuleDecision(upstream = RuleUpstream.Proxy(endpoint), action = action)
            }
            // 规则指的是一个已经不在列表里的代理。流量还是出去，
            // 但它说出来，而不是悄悄出去。
            return RuleDecision(
                upstream = RuleUpstream.Direct,
                action = action,
                note = "The proxy $action is not in the list, the traffic goes straight out"
            )
        }
        return RuleDecision(upstream = RuleUpstream.Direct)
    }

    /**
     * 规则指向一条链。链走得通就把它走一遍，走不通就直连出去并说明原因。
     */
    private fun decideChain(
        chainId: String,
        action: String,
        target: FlowTarget,
        proxies: List<ProxyEndpoint>,
        chains: Map<String, List<String>>
    ): RuleDecision {
        val ids = chains[chainId] ?: emptyList()
        if (ids.isEmpty()) {
            return RuleDecision(
                upstream = RuleUpstream.Direct,
                action = action,
                note = "The chain $action has no proxy in it, the traffic goes straight out"
            )
        }
        // udp 走不了链：只有 socks5 代理带得动它，一串代理没法被要求
        // 带着一个数据报走
        if (target.transport == FlowProtocol.UDP) {
            return RuleDecision(
                upstream = RuleUpstream.Direct,
                action = action,
                note = "UDP cannot walk a chain, the traffic goes straight out"
            )
        }
        val hops = mutableListOf<ProxyEndpoint>()
        for (id in ids) {
            val endpoint = proxies.firstOrNull { it.id == id }
            if (endpoint == null) {
                return RuleDecision(
                    upstream = RuleUpstream.Direct,
                    action = action,
                    note = "A proxy of the chain $action is not in the list, the traffic goes straight out"
                )
            }
            hops.add(endpoint)
        }
        val problems = chainProblems(hops)
        if (problems.isNotEmpty()) {
            return RuleDecision(
                upstream = RuleUpstream.Direct,
                action = action,
                note = "The chain $action cannot work: ${problems.joinToString("; ")}. " +
                    "The traffic goes straight out."
            )
        }
        return RuleDecision(upstream = RuleUpstream.Chain(hops), action = action)
    }

    /**
     * 一条由这些代理组成的链有什么不对。
     *
     * 类型是要查的，因为 http 代理不能待在中间：它用 CONNECT 开隧道，
     * 回话里可能留下字节，下一次握手会把它当成自己的回话读走。
     * 扩展查的是同样的东西（扩展里的 ChainPlan）。
     */
    fun chainProblems(hops: List<ProxyEndpoint>): List<String> {
        val out = mutableListOf<String>()
        if (hops.isEmpty()) {
            out.add("the chain has no proxy in it")
            return out
        }
        for (i in hops.indices) {
            val type = hops[i].type.lowercase()
            if (type.isEmpty()) {
                out.add("proxy ${i + 1} of the chain does not exist")
                continue
            }
            if (type != "socks5" && type != "socks4" && type != "http") {
                out.add(
                    "proxy ${i + 1} of the chain has the type '$type', " +
                        "it must be socks5, socks4 or http"
                )
                continue
            }
            // 只有最后一跳可以是 http 代理
            if (type == "http" && i != hops.size - 1) {
                out.add(
                    "proxy ${i + 1} of the chain is an http proxy, " +
                        "only the last proxy of a chain may be one"
                )
            }
        }
        for (i in 1 until hops.size) {
            if (hops[i].id == hops[i - 1].id) {
                out.add("the same proxy is used twice in a row")
                break
            }
        }
        return out
    }

    /** 一段文字是地址而不是名字。 */
    fun looksLikeAddress(text: String): Boolean {
        if (text.isEmpty()) return false
        if (text.contains(":")) return true
        val parts = text.split(".")
        if (parts.size != 4) return false
        for (part in parts) {
            val number = part.toIntOrNull() ?: return false
            if (number !in 0..255) return false
        }
        return true
    }
}
