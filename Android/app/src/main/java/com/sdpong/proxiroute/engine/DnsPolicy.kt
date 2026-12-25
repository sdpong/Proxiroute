package com.sdpong.proxiroute.engine

/**
 * WP15: the DNS policy layer, mirroring the macOS DNSPolicy semantics.
 *
 * It deliberately carries no Android types so it can be checked on the host.
 * Unknown or missing wire fields fall back to the defaults, which keeps an
 * older app and a newer profile readable on both sides.
 */
enum class DnsResolutionMode(val raw: String) {
    SYSTEM("system"),
    LOCAL("local"),
    REMOTE("remote");

    companion object {
        fun from(raw: String?): DnsResolutionMode =
            entries.firstOrNull { it.raw == raw?.trim()?.lowercase() } ?: SYSTEM
    }
}

enum class DnsAddressing(val raw: String) {
    ADDRESS("address"),
    HOSTNAME("hostname")
}

data class DnsResolver(val host: String, val port: Int)

sealed class DnsDecision {
    /** The name is excluded: the system resolver answers and no proxy learns it. */
    object Excluded : DnsDecision()

    /** Answer with this resolver; null means the resolver the system handed us. */
    data class Forward(val resolver: DnsResolver?) : DnsDecision()
}

data class DnsPolicy(
    val mode: DnsResolutionMode = DnsResolutionMode.SYSTEM,
    val ipv6: String = "automatic",
    val excludedDomains: List<String> = emptyList(),
    val upstreamResolvers: List<String> = emptyList(),
    val autoDetectUpstream: Boolean = true,
    val leakProtection: Boolean = false,
    val remoteResolvers: List<String> = defaultRemoteResolvers,
    val askTheNetworkWhenTheRoadIsDark: Boolean = false,
    val machineResolvers: List<String> = emptyList()
) {
    val resolvesRemotely: Boolean get() = mode == DnsResolutionMode.REMOTE

    /** The resolvers that are asked when a name is resolved from somewhere else. */
    val remoteResolverAddresses: List<DnsResolver>
        get() = (if (remoteResolvers.isEmpty()) defaultRemoteResolvers else remoteResolvers)
            .mapNotNull { normalizeResolver(it) }

    /** The resolver to ask, nil means the one the system handed us. */
    val preferredResolver: String?
        get() = upstreamResolvers.firstOrNull { normalizeResolver(it) != null }

    fun preferredResolverAddress(): DnsResolver? = preferredResolver?.let { normalizeResolver(it) }

    fun isExcluded(domain: String): Boolean {
        val name = domain.lowercase().trim('.')
        if (name.isEmpty()) return false
        return excludedDomains.any { matches(it, name) }
    }

    fun decision(domain: String): DnsDecision {
        if (isExcluded(domain)) return DnsDecision.Excluded
        return DnsDecision.Forward(preferredResolverAddress())
    }

    fun addressing(domain: String): DnsAddressing? {
        if (isExcluded(domain)) return DnsAddressing.ADDRESS
        if (leakProtection) return DnsAddressing.HOSTNAME
        return when (mode) {
            DnsResolutionMode.SYSTEM -> null
            DnsResolutionMode.LOCAL -> DnsAddressing.ADDRESS
            DnsResolutionMode.REMOTE -> DnsAddressing.HOSTNAME
        }
    }

    fun remoteFallbackReason(name: String?, excluded: Boolean): String? {
        if (excluded) return "the name is on the exclusion list"
        if (!resolvesRemotely) return "the policy does not resolve names remotely"
        if (name.isNullOrEmpty()) return "the answer carries no name"
        if (isExcluded(name)) return "the name is on the exclusion list"
        return null
    }

    fun toMap(): Map<String, Any> = linkedMapOf(
        "mode" to mode.raw,
        "ipv6" to ipv6,
        "excludedDomains" to excludedDomains,
        "upstreamResolvers" to upstreamResolvers,
        "autoDetectUpstream" to autoDetectUpstream,
        "leakProtection" to leakProtection,
        "remoteResolvers" to remoteResolvers,
        "askTheNetworkWhenTheRoadIsDark" to askTheNetworkWhenTheRoadIsDark,
        "machineResolvers" to machineResolvers
    )

    companion object {
        val defaultRemoteResolvers: List<String> =
            listOf("223.5.5.5", "8.8.8.8", "1.1.1.1", "9.9.9.9")

        fun fromMap(map: Map<String, Any?>?): DnsPolicy {
            if (map == null) return DnsPolicy()
            val defaults = DnsPolicy()
            fun list(key: String, fallback: List<String>): List<String> =
                (map[key] as? List<*>)?.mapNotNull { it as? String } ?: fallback
            fun flag(key: String, fallback: Boolean): Boolean = map[key] as? Boolean ?: fallback
            return DnsPolicy(
                mode = DnsResolutionMode.from(map["mode"] as? String),
                ipv6 = (map["ipv6"] as? String) ?: defaults.ipv6,
                excludedDomains = list("excludedDomains", defaults.excludedDomains),
                upstreamResolvers = list("upstreamResolvers", defaults.upstreamResolvers),
                autoDetectUpstream = flag("autoDetectUpstream", defaults.autoDetectUpstream),
                leakProtection = flag("leakProtection", defaults.leakProtection),
                remoteResolvers = list("remoteResolvers", defaults.remoteResolvers),
                askTheNetworkWhenTheRoadIsDark = flag(
                    "askTheNetworkWhenTheRoadIsDark",
                    defaults.askTheNetworkWhenTheRoadIsDark
                ),
                machineResolvers = list("machineResolvers", defaults.machineResolvers)
            )
        }

        /** Splits "1.1.1.1" or "1.1.1.1:5353" into a host and a port (default 53). */
        fun normalizeResolver(raw: String): DnsResolver? {
            val trimmed = raw.trim()
            if (trimmed.isEmpty() || trimmed.any { it.isWhitespace() }) return null
            // An IPv6 literal has colons of its own, so only split a single colon.
            if (trimmed.count { it == ':' } == 1) {
                val colon = trimmed.indexOf(':')
                val host = trimmed.substring(0, colon)
                val port = trimmed.substring(colon + 1).toIntOrNull() ?: return null
                if (host.isEmpty() || port <= 0 || port > 65535) return null
                return DnsResolver(host, port)
            }
            return DnsResolver(trimmed, 53)
        }

        /** Matches one exclusion pattern against a lower-case name. */
        fun matches(pattern: String, name: String): Boolean {
            val p = pattern.lowercase().trim('.')
            if (p.isEmpty()) return false
            if (p == "*") return true
            if (p.startsWith("*.")) {
                val suffix = p.substring(2)
                if (suffix.isEmpty()) return false
                return name.endsWith(".$suffix")
            }
            return p == name
        }
    }
}

/**
 * WP15: reads the question name out of a DNS query payload.
 *
 * A malformed or compressed question returns null and the caller keeps the
 * original destination rather than guessing a name.
 */
object DnsQuery {
    fun questionName(payload: ByteArray): String? {
        if (payload.size < 12) return null
        val qdCount = ((payload[4].toInt() and 0xff) shl 8) or (payload[5].toInt() and 0xff)
        if (qdCount <= 0) return null
        var pos = 12
        val labels = mutableListOf<String>()
        var steps = 0
        while (pos < payload.size && steps < 128) {
            val len = payload[pos].toInt() and 0xff
            if (len == 0) break
            if ((len and 0xC0) != 0) return null
            if (len > 63 || pos + 1 + len > payload.size) return null
            val label = String(payload, pos + 1, len, Charsets.US_ASCII)
            labels.add(label.lowercase())
            pos += 1 + len
            steps++
        }
        if (labels.isEmpty()) return null
        return labels.joinToString(".")
    }
}
