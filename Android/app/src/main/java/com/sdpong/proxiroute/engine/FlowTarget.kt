package com.sdpong.proxiroute.engine

/**
 * 一条流想去哪里。
 *
 * 主机的名字和它的地址是两回事：走代理的客户端可能给出一个名字，
 * 而网关模式在客户端的 dns 被劫持之前只认得地址。规则点了主机的时候，
 * 有名字就按名字算。
 */
data class FlowTarget(
    /** 主机的名字，认得的时候才有。 */
    val name: String? = null,
    /** 主机的地址，认得的时候才有。 */
    val address: String? = null,
    /**
     * 同一个主机的其他名字。
     *
     * 一个地址可以有很多名字，规则点了其中之一就得能匹配上。它们和上面
     * 的名字分开放，因为上面的名字是问代理服务器的那个：过期的名字会
     * 把流量带到错的地方去。
     */
    val aliases: List<String> = emptyList(),
    /** 端口。 */
    val port: Int,
    /** 协议。 */
    val transport: FlowProtocol = FlowProtocol.TCP,
    /** 这条流背后是谁，认得的时候才有。 */
    val owner: FlowOwner? = null
) {

    /**
     * 一种说不清是什么的主机：像地址就当地址，不像就当名字。
     * http 客户端说它想去哪里的时候不说那是个什么主机。
     */
    constructor(host: String, port: Int, transport: FlowProtocol = FlowProtocol.TCP) : this(
        name = if (ProxyRuleEngine.looksLikeAddress(host)) null else host,
        address = if (ProxyRuleEngine.looksLikeAddress(host)) host else null,
        port = port,
        transport = transport
    )

    /** 拿去和规则里的写法比的东西：先是名字，再是地址。 */
    val hostCandidates: List<String>
        get() {
            val out = mutableListOf<String>()
            if (!name.isNullOrEmpty()) out.add(name)
            for (alias in aliases) {
                if (alias.isNotEmpty() && !out.contains(alias)) out.add(alias)
            }
            if (!address.isNullOrEmpty() && !out.contains(address)) out.add(address)
            return out
        }

    /** 问代理服务器的那个主机：有名字就用名字。 */
    val proxyHost: String
        get() = hostCandidates.firstOrNull() ?: ""

    /**
     * 直连出去的时候连的那个主机。
     *
     * 有地址就连地址。名字只对会解析它的代理服务器有用，而过期的名字
     * 会把流量带到客户端没要求去的地方。
     */
    val directHost: String
        get() = address ?: proxyHost

    /** "host:port"，界面上显示的就是它。 */
    val text: String
        get() = "$proxyHost:$port"

    companion object {
        /** "host:port"，http 的 CONNECT 行就是这么写的。 */
        fun parse(hostPort: String): FlowTarget? {
            val text = hostPort.trim()
            if (text.isEmpty()) return null
            // ipv6 的地址是写在方括号里的
            if (text.startsWith("[")) {
                val end = text.indexOf(']')
                if (end < 0) return null
                // 方括号不是主机的一部分
                val host = text.substring(1, end)
                val rest = text.substring(end + 1)
                val port = if (rest.startsWith(":")) rest.substring(1).toIntOrNull() else null
                if (port == null || port <= 0 || port >= 65536) return null
                return FlowTarget(host = host, port = port)
            }
            val parts = text.split(":", limit = 2)
            if (parts.size != 2) return null
            val port = parts[1].toIntOrNull() ?: return null
            if (port <= 0 || port >= 65536) return null
            return FlowTarget(host = parts[0], port = port)
        }

        /**
         * 一个绝对 url，http 代理收到的是这种。
         *
         * 这个函数不叫 parse：Kotlin 里两个只差参数名的重载在位置上分不开，
         * 写错地方不会报错，只会安静地走错那个函数。swift 那边靠参数标签
         * 分开，kotlin 这边就靠名字。
         *
         * url 不写端口的时候，端口由 scheme 说是哪个：https 是 443，
         * 别的就是 defaultPort。
         */
        fun parseUrl(url: String, defaultPort: Int = 80): FlowTarget? {
            var rest = url
            var scheme = "http"
            val mark = rest.indexOf("://")
            if (mark >= 0) {
                scheme = rest.substring(0, mark).lowercase()
                rest = rest.substring(mark + 3)
            }
            // 斜杠前面是主机
            val slash = rest.indexOf('/')
            val authority = if (slash >= 0) rest.substring(0, slash) else rest
            // url 可能不写端口：那就由 scheme 说是哪个
            parse(hostPort = authority)?.let { return it }
            val host = authority.split(":", limit = 2).firstOrNull() ?: ""
            if (host.isEmpty()) return null
            val port = if (scheme == "https") 443 else defaultPort
            return FlowTarget(host = host, port = port)
        }
    }
}
