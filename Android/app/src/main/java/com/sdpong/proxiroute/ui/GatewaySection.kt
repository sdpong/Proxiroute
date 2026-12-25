package com.sdpong.proxiroute.ui

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.sdpong.proxiroute.core.AppCards
import com.sdpong.proxiroute.core.GatewayConfig
import com.sdpong.proxiroute.core.RuleText
import com.sdpong.proxiroute.engine.DnsPolicy
import com.sdpong.proxiroute.engine.DnsResolutionMode
import com.sdpong.proxiroute.engine.ProxyEndpoint
import com.sdpong.proxiroute.profile.ProfileExchange
import com.sdpong.proxiroute.probe.SimRow

/**
 * What the person has set up, and what the window shows of it.
 *
 * The settings are kept between the runs: a gateway that forgets its cards
 * every time the phone is locked is not a gateway, it is a test.
 */
class GatewayForm(private val context: Context) {

    var globalDirect by mutableStateOf(false)
    var directCard by mutableStateOf<Int?>(null)
    var proxyCard by mutableStateOf<Int?>(null)
    var proxyHost by mutableStateOf("")
    var proxyPort by mutableStateOf("")
    var proxyType by mutableStateOf("socks5")
    var proxyUser by mutableStateOf("")
    var proxyPassword by mutableStateOf("")
    var rules by mutableStateOf("")

    /**
     * The card the traffic of a program leaves by.
     *
     * One line per program: the name of the package and the subscription of
     * the card, separated by an equals sign. A name may end with a star and
     * then it covers the tree under it.
     */
    var appCards by mutableStateOf("")

    /** WP15: DNS policy fields, saved with the rest of the gateway settings. */
    var dnsMode by mutableStateOf("system")
    var dnsUpstream by mutableStateOf("")
    var dnsExcluded by mutableStateOf("")
    var dnsLeakProtection by mutableStateOf(false)

    /** The name of the proxy the rules point at. */
    val proxyId = PROXY_ID

    init {
        load()
    }

    /** The settings, as the gateway reads them. */
    fun config(): GatewayConfig {
        val endpoint = ProxyEndpoint(
            id = PROXY_ID,
            name = proxyHost,
            type = proxyType,
            host = proxyHost,
            port = proxyPort.toIntOrNull() ?: 0,
            username = proxyUser.ifEmpty { null },
            password = proxyPassword.ifEmpty { null }
        )
        val proxies = if (proxyHost.isNotBlank() && endpoint.port > 0) listOf(endpoint) else emptyList()
        return GatewayConfig(
            directCard = directCard,
            proxyCard = proxyCard,
            appCards = AppCards.parse(appCards.lines()),
            globalDirect = globalDirect,
            rules = RuleText.parse(rules.lines()),
            proxies = proxies,
            dnsPolicy = dnsPolicy()
        )
    }

    private fun dnsPolicy(): DnsPolicy = DnsPolicy(
        mode = DnsResolutionMode.from(dnsMode),
        upstreamResolvers = csv(dnsUpstream),
        excludedDomains = csv(dnsExcluded),
        leakProtection = dnsLeakProtection
    )

    private fun csv(raw: String): List<String> =
        raw.split(',', '\n').map { it.trim() }.filter { it.isNotEmpty() }

    /** WP15: the gateway settings as a schemaVersion 2 desktop profile. */
    fun exportProfileJson(): String =
        ProfileExchange.encode(ProfileExchange.fromGateway("android-gateway", config()))

    /** WP15: read a desktop profile and apply the proxy and rules to the form. */
    fun importProfileJson(text: String): Result<Unit> = runCatching {
        val document = ProfileExchange.decode(text)
        val applied = ProfileExchange.toGatewayConfig(document)
        val firstProxy = applied.proxies.firstOrNull()
        if (firstProxy != null) {
            proxyHost = firstProxy.host
            proxyPort = firstProxy.port.toString()
            proxyType = firstProxy.type
            proxyUser = firstProxy.username.orEmpty()
            proxyPassword = firstProxy.password.orEmpty()
        }
        rules = RuleText.write(applied.rules).joinToString("\n")
        val policy = applied.dnsPolicy
        dnsMode = policy.mode.raw
        dnsUpstream = policy.upstreamResolvers.joinToString("\n")
        dnsExcluded = policy.excludedDomains.joinToString("\n")
        dnsLeakProtection = policy.leakProtection
        save()
    }

    fun load() {
        val prefs = context.getSharedPreferences(NAME, Context.MODE_PRIVATE)
        globalDirect = prefs.getBoolean(KEY_GLOBAL, false)
        directCard = prefs.getInt(KEY_DIRECT, -1).takeIf { it >= 0 }
        proxyCard = prefs.getInt(KEY_PROXY, -1).takeIf { it >= 0 }
        proxyHost = prefs.getString(KEY_PROXY_HOST, "").orEmpty()
        proxyPort = prefs.getString(KEY_PROXY_PORT, "").orEmpty()
        proxyType = prefs.getString(KEY_PROXY_TYPE, "socks5").orEmpty()
        proxyUser = prefs.getString(KEY_PROXY_USER, "").orEmpty()
        proxyPassword = prefs.getString(KEY_PROXY_PASSWORD, "").orEmpty()
        rules = prefs.getString(KEY_RULES, "").orEmpty()
        appCards = prefs.getString(KEY_APP_CARDS, "").orEmpty()
        dnsMode = prefs.getString(KEY_DNS_MODE, "system").orEmpty()
        dnsUpstream = prefs.getString(KEY_DNS_UPSTREAM, "").orEmpty()
        dnsExcluded = prefs.getString(KEY_DNS_EXCLUDED, "").orEmpty()
        dnsLeakProtection = prefs.getBoolean(KEY_DNS_LEAK, false)
    }

    fun save() {
        val prefs = context.getSharedPreferences(NAME, Context.MODE_PRIVATE)
        prefs.edit()
            .putBoolean(KEY_GLOBAL, globalDirect)
            .putInt(KEY_DIRECT, directCard ?: -1)
            .putInt(KEY_PROXY, proxyCard ?: -1)
            .putString(KEY_PROXY_HOST, proxyHost)
            .putString(KEY_PROXY_PORT, proxyPort)
            .putString(KEY_PROXY_TYPE, proxyType)
            .putString(KEY_PROXY_USER, proxyUser)
            .putString(KEY_PROXY_PASSWORD, proxyPassword)
            .putString(KEY_RULES, rules)
            .putString(KEY_APP_CARDS, appCards)
            .putString(KEY_DNS_MODE, dnsMode)
            .putString(KEY_DNS_UPSTREAM, dnsUpstream)
            .putString(KEY_DNS_EXCLUDED, dnsExcluded)
            .putBoolean(KEY_DNS_LEAK, dnsLeakProtection)
            .apply()
    }

    companion object {
        const val PROXY_ID = "p1"
        private const val NAME = "gateway"
        private const val KEY_GLOBAL = "global_direct"
        private const val KEY_DIRECT = "direct_card"
        private const val KEY_PROXY = "proxy_card"
        private const val KEY_PROXY_HOST = "proxy_host"
        private const val KEY_PROXY_PORT = "proxy_port"
        private const val KEY_PROXY_TYPE = "proxy_type"
        private const val KEY_PROXY_USER = "proxy_user"
        private const val KEY_PROXY_PASSWORD = "proxy_password"
        private const val KEY_RULES = "rules"
        private const val KEY_APP_CARDS = "app_cards"
        private const val KEY_DNS_MODE = "dns_mode"
        private const val KEY_DNS_UPSTREAM = "dns_upstream"
        private const val KEY_DNS_EXCLUDED = "dns_excluded"
        private const val KEY_DNS_LEAK = "dns_leak_protection"
    }
}

/**
 * The window of the gateway.
 */
@Composable
fun GatewaySection(
    form: GatewayForm,
    cards: List<SimRow>,
    running: Boolean,
    onStart: () -> Unit,
    onStop: () -> Unit
) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(text = "网关", fontWeight = androidx.compose.ui.text.font.FontWeight.Bold, fontSize = 16.sp)
            Text(
                text = "接管本机流量，按规则决定每条流走直连还是代理，并从指定的卡出去。" +
                    "两张卡可以各走一路：直连走一张，代理走另一张。",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (running) {
                    Button(onClick = onStop) { Text("关网关") }
                } else {
                    Button(onClick = onStart) { Text("开网关") }
                }
                OutlinedButton(onClick = {
                    form.globalDirect = !form.globalDirect
                    form.save()
                }) { Text(if (form.globalDirect) "全局直连：开" else "全局直连：关") }
            }

            Text(text = "出口卡", fontWeight = androidx.compose.ui.text.font.FontWeight.Bold)
            if (cards.isEmpty()) {
                Text(
                    text = "没有找到卡：网关会从机器自己用的那张网出去。",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            cards.forEach { card ->
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(top = 10.dp)) {
                        Text(
                            text = "卡${card.slotIndex + 1} 订阅${card.subscriptionId} " +
                                "${card.carrierName ?: card.displayName ?: "?"}",
                            fontSize = 12.sp,
                            fontFamily = FontFamily.Monospace
                        )
                        if (card.dataNetworkUsable == false) {
                            Text(
                                text = "这台机器不给这张卡用（受限），选了会改走机器自己用的那张网",
                                fontSize = 11.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                    TextButton(onClick = {
                        form.directCard = if (form.directCard == card.subscriptionId) null else card.subscriptionId
                        form.save()
                    }) {
                        Text(
                            text = if (form.directCard == card.subscriptionId) "直连✓" else "→直连",
                            fontSize = 12.sp
                        )
                    }
                    TextButton(onClick = {
                        form.proxyCard = if (form.proxyCard == card.subscriptionId) null else card.subscriptionId
                        form.save()
                    }) {
                        Text(
                            text = if (form.proxyCard == card.subscriptionId) "代理✓" else "→代理",
                            fontSize = 12.sp
                        )
                    }
                }
            }

            Text(
                text = "直连出口：${form.directCard?.let { "卡$it" } ?: "机器自己用的那张网"} · " +
                    "代理出口：${form.proxyCard?.let { "卡$it" } ?: "同直连"}",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )

            Text(text = "按程序指定卡", fontWeight = androidx.compose.ui.text.font.FontWeight.Bold)
            Text(
                text = "一行一条：包名=订阅号。留空就是都不指定。" +
                    "名字后面可以加星号，那样管的是它底下的整棵树。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            OutlinedTextField(
                value = form.appCards,
                onValueChange = { form.appCards = it; form.save() },
                label = { Text("按程序指定卡") },
                placeholder = { Text("com.tencent.mm=3\ncom.facebook.katana=4") },
                modifier = Modifier.fillMaxWidth()
            )

            Text(text = "代理服务器", fontWeight = androidx.compose.ui.text.font.FontWeight.Bold)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = form.proxyHost,
                    onValueChange = { form.proxyHost = it; form.save() },
                    label = { Text("地址") },
                    singleLine = true,
                    modifier = Modifier.weight(2f)
                )
                OutlinedTextField(
                    value = form.proxyPort,
                    onValueChange = { form.proxyPort = it; form.save() },
                    label = { Text("端口") },
                    singleLine = true,
                    modifier = Modifier.weight(1f)
                )
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = form.proxyType,
                    onValueChange = { form.proxyType = it; form.save() },
                    label = { Text("类型 socks5/http") },
                    singleLine = true,
                    modifier = Modifier.weight(1f)
                )
                OutlinedTextField(
                    value = form.proxyUser,
                    onValueChange = { form.proxyUser = it; form.save() },
                    label = { Text("用户名") },
                    singleLine = true,
                    modifier = Modifier.weight(1f)
                )
            }

            Text(text = "DNS 策略", fontWeight = androidx.compose.ui.text.font.FontWeight.Bold)
            Text(
                text = "system：使用系统解析器；local / remote：按策略决定远程解析。排除域名用逗号或换行分隔。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            OutlinedTextField(
                value = form.dnsMode,
                onValueChange = { form.dnsMode = it; form.save() },
                label = { Text("DNS 模式（system/local/remote）") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            OutlinedTextField(
                value = form.dnsUpstream,
                onValueChange = { form.dnsUpstream = it; form.save() },
                label = { Text("上游解析器（逗号或换行分隔）") },
                modifier = Modifier.fillMaxWidth()
            )
            OutlinedTextField(
                value = form.dnsExcluded,
                onValueChange = { form.dnsExcluded = it; form.save() },
                label = { Text("排除域名（逗号或换行分隔）") },
                modifier = Modifier.fillMaxWidth()
            )
            OutlinedButton(onClick = {
                form.dnsLeakProtection = !form.dnsLeakProtection
                form.save()
            }) {
                Text(if (form.dnsLeakProtection) "防泄漏解析：开" else "防泄漏解析：关")
            }

            Text(text = "规则", fontWeight = androidx.compose.ui.text.font.FontWeight.Bold)
            Text(
                text = "一行一条：动作|主机|端口|包名。留空就是都匹配。" +
                    "代理的 id 是 ${form.proxyId}。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            OutlinedTextField(
                value = form.rules,
                onValueChange = { form.rules = it; form.save() },
                label = { Text("规则") },
                placeholder = { Text("DIRECT||443|\nBLOCK|*.ads.example.com||com.example.tracker") },
                modifier = Modifier.fillMaxWidth()
            )
        }
    }
}
