package com.sdpong.proxiroute.engine

/**
 * App 的一条规则，引擎需要的样子。
 *
 * macOS 那边的规则引擎里有一条 hasProgram：带程序的规则会被跳过，
 * 因为网关模式来的流量背后没有程序可认。安卓这边正好相反——隧道接管
 * 的就是本机 App 的流量，「按 App 指定走哪条路」正是产品的主功能，
 * 所以这条规则带不带程序，由 packages / uids 是不是空来表示。
 */
data class EngineRule(
    val action: String,
    val hosts: List<String> = emptyList(),
    val ports: List<String> = emptyList(),
    /** 规则点了哪些包：只有这些包的流量才归这条规则管。 */
    val packages: List<String> = emptyList(),
    /** 规则点了哪些 uid：只有这些 uid 的流量才归这条规则管。 */
    val uids: List<Int> = emptyList(),
    val enabled: Boolean = true,
    /** "TCP"、"UDP" 或 "BOTH"。 */
    val protocolMode: String = "BOTH"
) {

    /** 这条规则谈不谈这个协议。 */
    fun speaksAbout(transport: FlowProtocol): Boolean {
        val mode = protocolMode.trim().uppercase()
        if (mode == FlowProtocol.TCP.name) return transport == FlowProtocol.TCP
        if (mode == FlowProtocol.UDP.name) return transport == FlowProtocol.UDP
        return true
    }

    /** 这条规则谈不谈这个主机。 */
    fun speaksAbout(host: String): Boolean =
        hosts.isEmpty() || hosts.any { EngineRule.host(it, host) }

    /** 这条规则谈不谈这个端口。 */
    fun speaksAbout(port: Int): Boolean =
        ports.isEmpty() || ports.any { EngineRule.port(it, port) }

    /** 这条规则谈不谈这条流。 */
    fun speaksAbout(target: FlowTarget): Boolean {
        if (!enabled) return false
        if (!speaksAbout(target.transport)) return false
        if (!speaksAboutProgram(target.owner)) return false
        if (!speaksAbout(target.port)) return false
        if (hosts.isEmpty()) return true
        val candidates = target.hostCandidates
        if (candidates.isEmpty()) return false
        return candidates.any { speaksAbout(it) }
    }

    /**
     * 这条规则管不管这条流背后的程序。
     *
     * 不带程序的规则谁家的流量都管；带程序的规则只管它点了的那些，
     * packages 和 uids 都点了的话要同时满足。归属问不出来的时候
     *（隧道拿不到 uid 也拿不到包名），带程序的规则一律不匹配——宁可
     * 不管，也不能把一条流送到别的规则那里去。
     */
    private fun speaksAboutProgram(owner: FlowOwner?): Boolean {
        if (packages.isEmpty() && uids.isEmpty()) return true
        if (owner == null) return false
        if (uids.isNotEmpty()) {
            val uid = owner.uid ?: return false
            if (uid !in uids) return false
        }
        if (packages.isNotEmpty()) {
            val owned = owner.packages
            if (owned.isEmpty()) return false
            val hit = packages.any { pattern -> owned.any { pkg -> packageMatches(pattern, pkg) } }
            if (!hit) return false
        }
        return true
    }

    companion object {
        /**
         * 主机的写法："*.example.com"、"example.com"、"1.2.3.*"。
         */
        fun host(pattern: String, matches: String): Boolean {
            val p = pattern.trim().lowercase()
            val h = matches.lowercase()
            if (p.isEmpty()) return false
            if (!p.contains("*")) return p == h

            // "*.example.com" 是别的程序写规则的方式：example.com 的整棵树，
            // 顶层域也算在里面。
            //
            // 下面的星号要的是名字里含 ".example.com"，而顶层域 "example.com"
            // 里面并没有这一段。于是 "www.example.com" 被规则收了，
            // "example.com" 没有——一棵树，两个答案。用户在一个地方写下的
            // 名字只能有一个意思，所以顶层域在这里也一起问。
            //
            // 本 App 的扩展用同样的意思读同样的规则（AppProxyProvider 正是
            // 为此保留了规则的 "apex"），两个读者必须一致：网络的流量和本机
            // 的流量从不同的门进来，门后是同一条规则。
            if (p.startsWith("*.") && !p.substring(2).contains("*")) {
                val apex = p.substring(2)
                if (h == apex) return true
            }

            // 星号之间的那些段要按顺序都在
            var rest = h
            val pieces = p.split("*").filter { it.isNotEmpty() }.toMutableList()
            // 以星号开头的写法可以匹配第一段之前的任何东西
            if (p.startsWith("*")) {
                val first = pieces.firstOrNull()
                if (first != null) {
                    val at = rest.indexOf(first)
                    if (at < 0) return false
                    rest = rest.substring(at + first.length)
                    pieces.removeAt(0)
                }
            }
            for (piece in pieces) {
                val at = rest.indexOf(piece)
                if (at < 0) return false
                rest = rest.substring(at + piece.length)
            }
            return true
        }

        /**
         * 端口的写法："80"、"8000-9000"、"*"。
         */
        fun port(pattern: String, matches: Int): Boolean {
            val p = pattern.trim()
            if (p.isEmpty() || p == "*") return true
            val dash = p.indexOf('-')
            if (dash >= 0) {
                val low = p.substring(0, dash).toIntOrNull() ?: -1
                val high = p.substring(dash + 1).toIntOrNull() ?: -1
                return matches >= low && matches <= high
            }
            return p.toIntOrNull() == matches
        }

        /**
         * 规则点的包是不是这个包的流量。
         *
         * 精确相等，或者前缀通配："com.foo.*" 命中 "com.foo.bar"。
         * 星号前面的那一段连着点一起，就是包名得有的开头。
         */
        private fun packageMatches(pattern: String, pkg: String): Boolean {
            val p = pattern.trim()
            if (p.isEmpty()) return false
            if (p == pkg) return true
            if (p.endsWith("*")) return pkg.startsWith(p.dropLast(1))
            return false
        }
    }
}
