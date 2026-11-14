package com.sdpong.proxiroute.engine

/**
 * 一条流的流量从哪儿出去。
 */
sealed class RuleUpstream {
    /** 直连。 */
    object Direct : RuleUpstream() {
        override val proxyName: String = "Direct"
    }

    /** 拦掉。 */
    object Blocked : RuleUpstream() {
        override val proxyName: String = "BLOCK"
    }

    /** 走一个代理。 */
    data class Proxy(val endpoint: ProxyEndpoint) : RuleUpstream() {
        override val proxyName: String
            get() = if (endpoint.name.isEmpty()) endpoint.label else endpoint.name
    }

    /** 走一条链，按顺序走过里面的每一跳。 */
    data class Chain(val hops: List<ProxyEndpoint>) : RuleUpstream() {
        override val proxyName: String
            get() = hops.joinToString(" -> ") { if (it.name.isEmpty()) it.label else it.name }
    }

    /**
     * 出口的名字，界面上显示的就是它。
     *
     * 直连是 "Direct"，拦掉是 "BLOCK"，代理是代理的名字，
     * 链是它每一跳的名字。
     *
     * 它写在这儿而不写在 App 的服务里，是因为网关模式对同一个出口显示
     * 的是同一个名字：同一个名字写两遍，就是一个名字两个意思。
     */
    abstract val proxyName: String
}
