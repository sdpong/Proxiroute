package com.sdpong.proxiroute.profile

import com.sdpong.proxiroute.core.GatewayConfig
import com.sdpong.proxiroute.engine.DnsPolicy
import com.sdpong.proxiroute.engine.EngineRule
import com.sdpong.proxiroute.engine.ProxyEndpoint

/**
 * WP15: profile interop with the desktop apps.
 *
 * The canonical shape is the frozen schemaVersion 2 document (ProfileSchema):
 * proxyConfigs / proxyRules / proxyChains and the document settings. Legacy
 * macOS lowercase documents and Windows/Linux PascalCase documents are read
 * too, so a profile exported anywhere can be imported on the phone.
 *
 * A plaintext password is never written: an imported legacy password is kept
 * only in memory (legacyPassword) and dropped by encode().
 */
class ProfileFormatException(message: String) : Exception(message)

data class ProfileProxy(
    val id: String,
    val name: String = "",
    val type: String = "",
    val host: String = "",
    val port: Int = 0,
    val username: String? = null,
    val credentialRef: Map<String, Any?>? = null,
    val sendDomain: Boolean = true,
    val sendAppId: Boolean = false,
    val auth: Map<String, Any?>? = null,
    val tls: Map<String, Any?>? = null,
    val legacyPassword: String? = null,
    val extras: Map<String, Any?> = emptyMap()
)

data class ProfileRule(
    val id: String,
    val name: String = "",
    val comment: String = "",
    val processNames: String = "",
    val targetHosts: String = "",
    val targetPorts: String = "",
    val protocol: String = "BOTH",
    val action: String = "DIRECT",
    val enabled: Boolean = true,
    val outboundInterface: String = "",
    val clientMatch: Map<String, Any?>? = null,
    val extras: Map<String, Any?> = emptyMap()
)

data class ProfileChain(
    val id: String,
    val name: String = "",
    val proxies: List<String> = emptyList(),
    val policy: Map<String, Any?>? = null,
    val extras: Map<String, Any?> = emptyMap()
)

data class ProfileDocument(
    val schemaVersion: Int = ProfileExchange.currentVersion,
    val name: String = "profile",
    val proxyConfigs: List<ProfileProxy> = emptyList(),
    val proxyRules: List<ProfileRule> = emptyList(),
    val proxyChains: List<ProfileChain> = emptyList(),
    val dnsEnabled: Boolean = true,
    val dnsPolicy: Map<String, Any?>? = null,
    val trafficLoggingEnabled: Boolean = true,
    val closeToMenuBar: Boolean = false,
    val runAtStartup: Boolean = false,
    val routing: Map<String, Any?>? = null,
    val extras: Map<String, Any?> = emptyMap()
)

object ProfileExchange {
    const val currentVersion = 2

    private val documentKnown = setOf(
        "schemaVersion", "SchemaVersion", "name", "Name", "proxyConfigs", "ProxyConfigs",
        "proxyRules", "ProxyRules", "proxyChains", "ProxyChains", "dnsEnabled", "DnsEnabled",
        "dnsPolicy", "DnsPolicy", "trafficLoggingEnabled", "TrafficLoggingEnabled",
        "closeToMenuBar", "CloseToMenuBar", "runAtStartup", "RunAtStartup", "routing", "Routing"
    )
    private val proxyKnown = setOf(
        "id", "Id", "name", "Name", "type", "Type", "host", "Host", "port", "Port",
        "username", "Username", "password", "Password", "credentialRef", "CredentialRef",
        "sendDomain", "SendDomainToProxy", "sendAppId", "SendAppIdToProxy",
        "auth", "Auth", "tls", "TLS"
    )
    private val ruleKnown = setOf(
        "id", "Id", "localId", "LocalId", "name", "Name", "comment", "Comment",
        "processNames", "ProcessNames", "targetHosts", "TargetHosts",
        "targetDomains", "TargetDomains", "targetPorts", "TargetPorts",
        "protocol", "Protocol", "ruleProtocol", "RuleProtocol",
        "action", "Action", "proxyConfigId", "ProxyConfigId",
        "enabled", "Enabled", "outboundInterface", "OutboundInterface",
        "clientMatch", "ClientMatch"
    )
    private val chainKnown = setOf(
        "id", "Id", "name", "Name", "proxies", "Proxies", "proxyIds", "ProxyIds",
        "ProxyConfigIds", "policy", "Policy"
    )

    fun decode(text: String): ProfileDocument {
        val root = try {
            MiniJson.parse(text)
        } catch (e: MiniJson.ParseException) {
            throw ProfileFormatException("the profile is not valid JSON: ${e.message}")
        } ?: throw ProfileFormatException("the profile is not a JSON object")
        val obj = asObject(root) ?: throw ProfileFormatException("the profile is not a JSON object")

        val rawVersion = longValue(first(obj, "schemaVersion", "SchemaVersion"))
        if (rawVersion != null && rawVersion > currentVersion) {
            throw ProfileFormatException("the profile was written by schemaVersion $rawVersion; this build reads up to $currentVersion.")
        }
        val chains = asList(first(obj, "proxyChains", "ProxyChains")).mapNotNull(::parseChain)
        val chainIds = chains.map { it.id }.toSet()
        val proxies = asList(first(obj, "proxyConfigs", "ProxyConfigs")).mapNotNull(::parseProxy)
        val rules = asList(first(obj, "proxyRules", "ProxyRules")).mapNotNull { parseRule(it, chainIds) }
        return ProfileDocument(
            schemaVersion = currentVersion,
            name = stringValue(first(obj, "name", "Name")) ?: "profile",
            proxyConfigs = proxies,
            proxyRules = rules,
            proxyChains = chains,
            dnsEnabled = boolValue(first(obj, "dnsEnabled", "DnsEnabled")) ?: true,
            dnsPolicy = asObject(first(obj, "dnsPolicy", "DnsPolicy")),
            trafficLoggingEnabled = boolValue(first(obj, "trafficLoggingEnabled", "TrafficLoggingEnabled")) ?: true,
            closeToMenuBar = boolValue(first(obj, "closeToMenuBar", "CloseToMenuBar")) ?: false,
            runAtStartup = boolValue(first(obj, "runAtStartup", "RunAtStartup")) ?: false,
            routing = asObject(first(obj, "routing", "Routing")),
            extras = extrasOf(obj, documentKnown)
        )
    }

    fun encode(document: ProfileDocument, pretty: Boolean = true): String =
        MiniJson.write(encodeMap(document), pretty)

    fun encodeMap(document: ProfileDocument): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        out["schemaVersion"] = document.schemaVersion
        out["name"] = document.name
        out["proxyConfigs"] = document.proxyConfigs.map(::proxyMap)
        out["proxyRules"] = document.proxyRules.map(::ruleMap)
        out["proxyChains"] = document.proxyChains.map(::chainMap)
        out["dnsEnabled"] = document.dnsEnabled
        document.dnsPolicy?.let { out["dnsPolicy"] = it }
        out["trafficLoggingEnabled"] = document.trafficLoggingEnabled
        out["closeToMenuBar"] = document.closeToMenuBar
        out["runAtStartup"] = document.runAtStartup
        document.routing?.let { out["routing"] = it }
        for ((k, v) in document.extras) {
            if (k !in documentKnown) out[k] = v
        }
        return out
    }

    /** Builds a schemaVersion 2 document from the Android gateway settings. */
    fun fromGateway(name: String, config: GatewayConfig): ProfileDocument {
        val proxies = config.proxies.map { p ->
            ProfileProxy(
                id = p.id,
                name = p.name,
                type = p.type.lowercase(),
                host = p.host,
                port = p.port,
                username = p.username,
                sendDomain = true,
                sendAppId = false
            )
        }
        val chains = config.chains.map { (id, ids) -> ProfileChain(id = id, name = id, proxies = ids) }
        val rules = config.rules.mapIndexed { index, rule ->
            ProfileRule(
                id = "android-rule-${index + 1}",
                processNames = rule.packages.joinToString(","),
                targetHosts = rule.hosts.joinToString(","),
                targetPorts = rule.ports.joinToString(","),
                protocol = rule.protocolMode.uppercase(),
                action = rule.action,
                enabled = rule.enabled
            )
        }
        return ProfileDocument(
            schemaVersion = currentVersion,
            name = name,
            proxyConfigs = proxies,
            proxyRules = rules,
            proxyChains = chains,
            dnsPolicy = config.dnsPolicy.toMap()
        )
    }

    /**
     * Applies a decoded document to the gateway settings.
     *
     * Passwords are never in the document. A legacy plaintext password that
     * came in with an old profile is used in memory when present; a credential
     * reference may be resolved through the optional [credentials] map.
     */
    fun toGatewayConfig(
        document: ProfileDocument,
        credentials: Map<String, String> = emptyMap()
    ): GatewayConfig {
        val proxies = document.proxyConfigs.map { proxy ->
            val account = proxy.credentialRef?.let { stringValue(it["account"]) }
            val password = account?.let { credentials[it] } ?: proxy.legacyPassword
            ProxyEndpoint(
                id = proxy.id,
                name = proxy.name,
                type = proxy.type.lowercase(),
                host = proxy.host,
                port = proxy.port,
                username = proxy.username,
                password = password
            )
        }
        val chains = document.proxyChains.associate { it.id to it.proxies }
        val rules = document.proxyRules.map { rule ->
            EngineRule(
                action = rule.action,
                hosts = splitTokens(rule.targetHosts),
                ports = splitTokens(rule.targetPorts),
                packages = splitTokens(rule.processNames),
                enabled = rule.enabled,
                protocolMode = rule.protocol.uppercase().ifEmpty { "BOTH" }
            )
        }
        return GatewayConfig(
            rules = rules,
            proxies = proxies,
            chains = chains,
            dnsPolicy = DnsPolicy.fromMap(document.dnsPolicy)
        )
    }

    private fun proxyMap(proxy: ProfileProxy): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        out["id"] = proxy.id
        out["name"] = proxy.name
        out["type"] = proxy.type
        out["host"] = proxy.host
        out["port"] = proxy.port
        proxy.username?.let { out["username"] = it }
        proxy.credentialRef?.let { out["credentialRef"] = it }
        out["sendDomain"] = proxy.sendDomain
        out["sendAppId"] = proxy.sendAppId
        proxy.auth?.let { out["auth"] = it }
        proxy.tls?.let { out["tls"] = it }
        for ((k, v) in proxy.extras) {
            if (k !in proxyKnown && k != "legacyPassword") out[k] = v
        }
        return out
    }

    private fun ruleMap(rule: ProfileRule): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        out["id"] = rule.id
        out["name"] = rule.name
        if (rule.comment.isNotEmpty()) out["comment"] = rule.comment
        out["processNames"] = rule.processNames
        out["targetHosts"] = rule.targetHosts
        out["targetPorts"] = rule.targetPorts
        out["protocol"] = rule.protocol
        out["action"] = rule.action
        out["enabled"] = rule.enabled
        if (rule.outboundInterface.isNotEmpty()) out["outboundInterface"] = rule.outboundInterface
        rule.clientMatch?.let { out["clientMatch"] = it }
        for ((k, v) in rule.extras) {
            if (k !in ruleKnown) out[k] = v
        }
        return out
    }

    private fun chainMap(chain: ProfileChain): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        out["id"] = chain.id
        out["name"] = chain.name
        out["proxies"] = chain.proxies
        chain.policy?.let { out["policy"] = it }
        for ((k, v) in chain.extras) {
            if (k !in chainKnown) out[k] = v
        }
        return out
    }

    private fun parseProxy(raw: Any?): ProfileProxy? {
        val obj = asObject(raw) ?: return null
        val id = idString(first(obj, "id", "Id")) ?: return null
        return ProfileProxy(
            id = id,
            name = stringValue(first(obj, "name", "Name")) ?: "",
            type = (stringValue(first(obj, "type", "Type")) ?: "").lowercase(),
            host = stringValue(first(obj, "host", "Host")) ?: "",
            port = intValue(first(obj, "port", "Port")) ?: 0,
            username = stringValue(first(obj, "username", "Username")),
            credentialRef = asObject(first(obj, "credentialRef", "CredentialRef")),
            sendDomain = boolValue(first(obj, "sendDomain", "SendDomainToProxy")) ?: true,
            sendAppId = boolValue(first(obj, "sendAppId", "SendAppIdToProxy")) ?: false,
            auth = asObject(first(obj, "auth", "Auth")),
            tls = asObject(first(obj, "tls", "TLS")),
            legacyPassword = stringValue(first(obj, "password", "Password")),
            extras = extrasOf(obj, proxyKnown)
        )
    }

    private fun parseRule(raw: Any?, chainIds: Set<String>): ProfileRule? {
        val obj = asObject(raw) ?: return null
        val id = idString(first(obj, "id", "Id", "localId", "LocalId")) ?: return null
        val rawAction = stringValue(first(obj, "action", "Action")) ?: "DIRECT"
        val action = if (rawAction.uppercase() == "PROXY") {
            val proxyId = idString(first(obj, "proxyConfigId", "ProxyConfigId"))
            when {
                proxyId == null -> "DIRECT"
                chainIds.contains(proxyId) -> "chain:$proxyId"
                else -> proxyId
            }
        } else {
            rawAction
        }
        val hosts = listOfNotNull(
            stringValue(first(obj, "targetHosts", "TargetHosts")),
            stringValue(first(obj, "targetDomains", "TargetDomains"))
        ).filter { it.isNotEmpty() }.joinToString(",")
        return ProfileRule(
            id = id,
            name = stringValue(first(obj, "name", "Name")) ?: "",
            comment = stringValue(first(obj, "comment", "Comment")) ?: "",
            processNames = stringValue(first(obj, "processNames", "ProcessNames")) ?: "",
            targetHosts = hosts,
            targetPorts = stringValue(first(obj, "targetPorts", "TargetPorts")) ?: "",
            protocol = (stringValue(first(obj, "protocol", "Protocol", "ruleProtocol", "RuleProtocol")) ?: "BOTH").uppercase(),
            action = action,
            enabled = boolValue(first(obj, "enabled", "Enabled")) ?: true,
            outboundInterface = stringValue(first(obj, "outboundInterface", "OutboundInterface")) ?: "",
            clientMatch = asObject(first(obj, "clientMatch", "ClientMatch")),
            extras = extrasOf(obj, ruleKnown)
        )
    }

    private fun parseChain(raw: Any?): ProfileChain? {
        val obj = asObject(raw) ?: return null
        val id = idString(first(obj, "id", "Id")) ?: return null
        val proxies = stringList(first(obj, "proxies", "Proxies"))
            ?: stringList(first(obj, "proxyIds", "ProxyIds"))
            ?: stringList(first(obj, "ProxyConfigIds"))
            ?: emptyList()
        return ProfileChain(
            id = id,
            name = stringValue(first(obj, "name", "Name")) ?: "",
            proxies = proxies,
            policy = asObject(first(obj, "policy", "Policy")),
            extras = extrasOf(obj, chainKnown)
        )
    }

    private fun splitTokens(text: String): List<String> =
        text.split(Regex("[,;\\n\\r]+")).map { it.trim() }.filter { it.isNotEmpty() }

    private fun first(obj: Map<String, Any?>, vararg keys: String): Any? {
        for (key in keys) if (obj.containsKey(key)) return obj[key]
        return null
    }

    private fun asObject(value: Any?): Map<String, Any?>? {
        val map = value as? Map<*, *> ?: return null
        val out = LinkedHashMap<String, Any?>()
        for ((k, v) in map) out[k.toString()] = v
        return out
    }

    private fun asList(value: Any?): List<Any?> = (value as? List<*>)?.map { it } ?: emptyList()

    private fun extrasOf(obj: Map<String, Any?>, known: Set<String>): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        for ((k, v) in obj) if (k !in known) out[k] = v
        return out
    }

    private fun stringValue(value: Any?): String? = value as? String

    private fun idString(value: Any?): String? = when (value) {
        is String -> value.trim().ifEmpty { null }
        is Number -> value.toLong().toString()
        else -> null
    }

    private fun boolValue(value: Any?): Boolean? = value as? Boolean

    private fun intValue(value: Any?): Int? = when (value) {
        is Number -> value.toInt()
        is String -> value.trim().toIntOrNull()
        else -> null
    }

    private fun longValue(value: Any?): Long? = when (value) {
        is Number -> value.toLong()
        is String -> value.trim().toLongOrNull()
        else -> null
    }

    private fun stringList(value: Any?): List<String>? {
        val list = value as? List<*> ?: return null
        return list.mapNotNull { idString(it) }
    }
}
