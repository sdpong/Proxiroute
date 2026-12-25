package com.sdpong.proxiroute

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.sdpong.proxiroute.core.GatewaySettings
import com.sdpong.proxiroute.core.GatewayTunnelService
import com.sdpong.proxiroute.probe.CaptureTunnelService
import com.sdpong.proxiroute.probe.EgressAnswer
import com.sdpong.proxiroute.probe.EgressProbe
import com.sdpong.proxiroute.probe.NetworkId
import com.sdpong.proxiroute.probe.NetworkInventory
import com.sdpong.proxiroute.probe.NetworkRow
import com.sdpong.proxiroute.probe.OwnerAnswer
import com.sdpong.proxiroute.probe.ProbeRepository
import com.sdpong.proxiroute.probe.ReportWriter
import com.sdpong.proxiroute.probe.SeenFlow
import com.sdpong.proxiroute.probe.SelfTest
import com.sdpong.proxiroute.probe.SimRow
import com.sdpong.proxiroute.ui.GatewayForm
import com.sdpong.proxiroute.ui.GatewaySection
import com.sdpong.proxiroute.ui.theme.ProxiRouteTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The window of the probe.
 *
 * The probe answers three questions, and the window shows the answers:
 *
 *   1. Which networks does the machine have, and which card is each of them?
 *   2. When a connection goes out, can the machine say which app opened it?
 *   3. Can one socket be told to leave by one card while the rest of the
 *      machine uses another one?
 *
 * The third one is the one the whole two-card design rests on, so the button
 * that answers it is on every network.
 */
class MainActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            ProxiRouteTheme {
                Surface(modifier = Modifier.fillMaxSize()) {
                    ProbeScreen()
                }
            }
        }
    }
}

@Composable
private fun ProbeScreen() {
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()

    val inventory = remember { NetworkInventory(context) }
    val egressProbe = remember { EgressProbe() }
    val prefs = remember { context.getSharedPreferences("probe", Context.MODE_PRIVATE) }

    val networks by ProbeRepository.networks.collectAsState()
    val sims by ProbeRepository.sims.collectAsState()
    val flows by ProbeRepository.flows.collectAsState()
    val tunnelRunning by ProbeRepository.tunnelRunning.collectAsState()
    val tunnelTarget by ProbeRepository.tunnelTarget.collectAsState()
    val manualCards by ProbeRepository.manualCards.collectAsState()
    val notes by ProbeRepository.notes.collectAsState()

    val egressResults = remember { mutableStateMapOf<Long, EgressAnswer>() }
    val gatewayForm = remember { GatewayForm(context) }
    val gatewayRunning by GatewaySettings.running.collectAsState()
    val gatewayFlows by GatewaySettings.flows.collectAsState()
    val gatewayNotes by GatewaySettings.notes.collectAsState()
    var pendingGateway by remember { mutableStateOf(false) }
    var target by remember { mutableStateOf(CaptureTunnelService.DEFAULT_TARGET) }
    var busy by remember { mutableStateOf(false) }

    val phoneStateGranted =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_PHONE_STATE) ==
            PackageManager.PERMISSION_GRANTED
    val notificationGranted =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            true
        }

    fun refresh() {
        scope.launch {
            val manual = ProbeRepository.manualCards.value
            val loaded = withContext(Dispatchers.IO) {
                inventory.networks(manual) to inventory.sims(manual)
            }
            ProbeRepository.setNetworks(loaded.first)
            ProbeRepository.setSims(loaded.second)
            if (!inventory.canReadCards()) {
                ProbeRepository.note("读不到卡：需要「电话」权限")
            }
        }
    }

    val phoneStateLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        ProbeRepository.note(if (granted) "已拿到电话权限" else "没有电话权限，卡的信息读不全")
        refresh()
    }

    val notificationLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        ProbeRepository.note(if (granted) "已拿到通知权限" else "没有通知权限，隧道通知看不到")
    }

    val vpnLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        if (result.resultCode != Activity.RESULT_OK) {
            ProbeRepository.note("用户没有同意隧道")
            return@rememberLauncherForActivityResult
        }
        if (pendingGateway) {
            pendingGateway = false
            GatewaySettings.setConfig(gatewayForm.config())
            startGatewayService(context)
            GatewaySettings.note("命令：开网关")
        } else {
            startTunnelService(context, target)
        }
    }

    // The notes the person put on the networks by hand are kept between
    // runs: they are the answer of a human to a question the machine could
    // not answer.
    LaunchedEffect(Unit) {
        val stored = prefs.getStringSet(KEY_MANUAL_CARDS, emptySet()).orEmpty()
        if (stored.isNotEmpty()) {
            val map = HashMap<Long, Int>()
            for (entry in stored) {
                val parts = entry.split(':')
                val networkId = parts.getOrNull(0)?.toLongOrNull() ?: continue
                val cardId = parts.getOrNull(1)?.toIntOrNull() ?: continue
                map[networkId] = cardId
            }
            ProbeRepository.setManualCards(map)
        }
        refresh()
    }

    LaunchedEffect(manualCards) {
        val encoded = manualCards.entries.map { "${it.key}:${it.value}" }.toSet()
        prefs.edit().putStringSet(KEY_MANUAL_CARDS, encoded).apply()
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(
            text = "ProxiRoute 能力探针",
            fontSize = 22.sp,
            fontWeight = FontWeight.Bold
        )
        Text(
            text = "不是网关本体，只回答三件事：网络与卡的对应、连接归属能不能认出来、能不能指定一张卡出去。",
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )

        SectionCard("机器与权限") {
            InfoRow("平台", inventory.platform())
            InfoRow("读卡权限", if (phoneStateGranted) "已给" else "没给（卡的信息会缺）")
            InfoRow("通知权限", if (notificationGranted) "已给" else "没给（隧道通知看不到）")
            InfoRow("隧道", if (tunnelRunning) "开着，抓 $tunnelTarget" else "关着")
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.padding(top = 8.dp)
            ) {
                Button(onClick = { refresh() }) { Text("刷新") }
                if (!phoneStateGranted) {
                    OutlinedButton(onClick = {
                        phoneStateLauncher.launch(Manifest.permission.READ_PHONE_STATE)
                    }) { Text("给电话权限") }
                }
                if (!notificationGranted) {
                    OutlinedButton(onClick = {
                        notificationLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                    }) { Text("给通知权限") }
                }
            }
        }

        SectionCard("卡") {
            if (sims.isEmpty()) {
                Text("没有读到卡。单卡机、或权限没给。", fontSize = 13.sp)
            }
            sims.forEach { card ->
                Card(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 4.dp),
                    colors = androidx.compose.material3.CardDefaults.cardColors(
                        containerColor = MaterialTheme.colorScheme.surfaceVariant
                    )
                ) {
                    Column(Modifier.padding(12.dp)) {
                        Text(
                            text = "卡${card.slotIndex + 1} · 订阅 ${card.subscriptionId}",
                            fontWeight = FontWeight.Bold
                        )
                        Text(
                            text = listOfNotNull(
                                card.carrierName,
                                card.displayName,
                                card.countryIso,
                                card.mcc?.let { "MCC $it" },
                                card.mnc?.let { "MNC $it" }
                            ).joinToString(" · ").ifEmpty { "没有可读的信息" },
                            fontSize = 13.sp
                        )
                        Text(
                            text = "数据网络：${
                                card.dataNetwork?.let { network -> NetworkId.of(network).toString() } ?: "取不到"
                            }（${card.mappingSource}）",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        if (card.linkedNetworkIds.isNotEmpty()) {
                            Text(
                                text = "人工标注到：${card.linkedNetworkIds.joinToString(", ")}",
                                fontSize = 12.sp
                            )
                        }
                    }
                }
            }
        }

        SectionCard("网络与出口") {
            Text(
                text = "每条网络都能单独测一次：把一个 socket 绑在这张网络上，看它从哪个地址出去。" +
                    "两张卡的本地地址不同，出口不同，就说明「一条流指定一张卡」在系统层面成立。",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            if (networks.isEmpty()) {
                Text("还没有读到网络，点「刷新」。", fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
            }
            networks.forEach { row ->
                NetworkCard(
                    row = row,
                    sims = sims,
                    egress = egressResults[row.id],
                    busy = busy,
                    onProbe = {
                        scope.launch {
                            busy = true
                            val answer = withContext(Dispatchers.IO) {
                                egressProbe.probe(row.network, labelOf(row))
                            }
                            egressResults[row.id] = answer
                            busy = false
                        }
                    },
                    onAssign = { cardId ->
                        val current = ProbeRepository.manualCards.value.toMutableMap()
                        if (cardId == null) {
                            current.remove(row.id)
                        } else {
                            current[row.id] = cardId
                        }
                        ProbeRepository.setManualCards(current)
                        refresh()
                    }
                )
            }
        }

        SectionCard("诊断隧道（只抓不转）") {
            Text(
                text = "隧道把包拿来看一眼就丢掉：被抓到的连接会失败，这是故意的。" +
                    "抓单个地址时机器照常能用；抓全部时机器会断网。",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            OutlinedTextField(
                value = target,
                onValueChange = { target = it },
                label = { Text("抓取目标（IP、网段，或 all）") },
                singleLine = true,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 8.dp)
            )
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.padding(top = 8.dp)
            ) {
                if (tunnelRunning) {
                    Button(onClick = { stopTunnelService(context) }) { Text("停隧道") }
                } else {
                    Button(onClick = {
                        val consent = VpnService.prepare(context)
                        if (consent != null) {
                            vpnLauncher.launch(consent)
                        } else {
                            startTunnelService(context, target)
                        }
                    }) { Text("开隧道") }
                }
                OutlinedButton(onClick = { SelfTest.run(target) }) { Text("自测连接") }
                OutlinedButton(onClick = { ProbeRepository.clearFlows() }) { Text("清空连接") }
            }
            if (tunnelRunning) {
                Text(
                    text = "隧道开着：被抓目标的连接会超时，这是隧道只看不转造成的，不是坏了。",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(top = 8.dp)
                )
            }
            val known = flows.count { it.answer is OwnerAnswer.Known }
            InfoRow("归属命中率", "$known / ${flows.size}")
        }

        SectionCard("看到的连接") {
            if (flows.isEmpty()) {
                Text("还没有看到连接。", fontSize = 13.sp)
            }
            flows.take(30).forEach { flow -> FlowRow(flow) }
        }

        SectionCard("网关") {
            GatewaySection(
                form = gatewayForm,
                cards = sims,
                running = gatewayRunning,
                onStart = {
                    GatewaySettings.setConfig(gatewayForm.config())
                    val consent = VpnService.prepare(context)
                    if (consent != null) {
                        pendingGateway = true
                        vpnLauncher.launch(consent)
                    } else {
                        startGatewayService(context)
                    }
                },
                onStop = { stopGatewayService(context) }
            )
        }

        SectionCard("网关的连接") {
            if (gatewayFlows.isEmpty()) {
                Text("网关还没有看到连接。", fontSize = 13.sp)
            }
            gatewayFlows.take(30).forEach { flow ->
                Column(Modifier.padding(vertical = 3.dp)) {
                    Text(
                        text = "${flow.transport} ${flow.remote}:${flow.port} → ${flow.exit}",
                        fontSize = 12.sp,
                        fontFamily = FontFamily.Monospace
                    )
                    Text(
                        text = flow.owner,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    TextButton(onClick = { killGatewayFlow(context, flow.key) }) {
                        Text("终止", fontSize = 12.sp)
                    }
                }
            }
        }

        SectionCard("网关的日志") {
            gatewayNotes.takeLast(12).reversed().forEach { note ->
                Text(
                    text = note,
                    fontSize = 12.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }

        SectionCard("日志") {
            notes.takeLast(12).reversed().forEach { note ->
                Text(
                    text = note,
                    fontSize = 12.sp,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }

        SectionCard("报告") {
            Text(
                text = "把这一次探针看到的东西写成文件，方便在电脑上核对。",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            OutlinedButton(
                onClick = {
                    scope.launch {
                        val file = withContext(Dispatchers.IO) {
                            ReportWriter.write(context, networks, sims, flows)
                        }
                        ProbeRepository.note("报告已写入：${file.absolutePath}")
                    }
                },
                modifier = Modifier.padding(top = 8.dp)
            ) { Text("导出报告") }
        }

        Spacer(Modifier.height(24.dp))
    }
}

/** One network, its card, and the result of the trip that was made on it. */
@Composable
private fun NetworkCard(
    row: NetworkRow,
    sims: List<SimRow>,
    egress: EgressAnswer?,
    busy: Boolean,
    onProbe: () -> Unit,
    onAssign: (Int?) -> Unit
) {
    Card(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp),
        colors = androidx.compose.material3.CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surface
        )
    ) {
        Column(Modifier.padding(12.dp)) {
            Text(
                text = "网络 ${row.id} · ${row.transports.joinToString("/").ifEmpty { "未知" }}",
                fontWeight = FontWeight.Bold
            )
            Text(
                text = "接口 ${row.interfaceName ?: "?"} · 地址 ${row.addresses.joinToString(", ").ifEmpty { "?" }}",
                fontSize = 12.sp,
                fontFamily = FontFamily.Monospace
            )
            Text(
                text = "卡：${
                    when {
                        row.subscriptionId != null -> "订阅 ${row.subscriptionId}（${row.cardName ?: "无名"}）"
                        else -> "未识别"
                    }
                } · 来源：${row.mappingSource} · " +
                    (if (row.isValidated) "已验证" else "未验证") +
                    (if (row.isMetered) " · 计费" else ""),
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )

            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.padding(top = 8.dp)
            ) {
                OutlinedButton(onClick = onProbe, enabled = !busy) { Text("测出口") }
                if (sims.isNotEmpty()) {
                    sims.forEach { card ->
                        TextButton(onClick = { onAssign(card.subscriptionId) }) {
                            Text(
                                text = "→卡${card.slotIndex + 1}",
                                fontSize = 12.sp
                            )
                        }
                    }
                    if (row.subscriptionId != null) {
                        TextButton(onClick = { onAssign(null) }) {
                            Text("清除", fontSize = 12.sp)
                        }
                    }
                }
            }

            if (egress != null) {
                Text(
                    text = "出口：${
                        egress.egressAddress ?: "外部没回答"
                    } · 本地：${egress.localAddress ?: "?"} · ${egress.milliseconds}ms",
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                    color = if (egress.ok) MaterialTheme.colorScheme.primary
                    else MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(top = 6.dp)
                )
                Text(
                    text = egress.message,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

/** One connection the tunnel saw and the answer about who sent it. */
@Composable
private fun FlowRow(flow: SeenFlow) {
    Column(Modifier.padding(vertical = 4.dp)) {
        Text(
            text = "${flow.sourceAddress}:${flow.sourcePort} → " +
                "${flow.destinationAddress}:${flow.destinationPort}",
            fontSize = 12.sp,
            fontFamily = FontFamily.Monospace
        )
        Text(
            text = when (val answer = flow.answer) {
                is OwnerAnswer.Known -> "归属：${answer.packages.joinToString(", ")} (uid ${answer.uid})"
                is OwnerAnswer.Unknown -> "归属：机器说这条连接不在隧道里"
                is OwnerAnswer.Refused -> "归属：机器拒绝了（只有活跃隧道应用能问）"
                is OwnerAnswer.Unsupported -> "归属：问不了（${answer.reason}）"
            },
            fontSize = 12.sp,
            color = if (flow.answer is OwnerAnswer.Known) MaterialTheme.colorScheme.primary
            else MaterialTheme.colorScheme.error
        )
    }
}

/** A block with a title. */
@Composable
private fun SectionCard(title: String, content: @Composable () -> Unit) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = androidx.compose.material3.CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surface
        )
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(text = title, fontWeight = FontWeight.Bold, fontSize = 16.sp)
            content()
        }
    }
}

/** One line of name and value. */
@Composable
private fun InfoRow(label: String, value: String) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.Top
    ) {
        Text(
            text = label,
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.width(96.dp)
        )
        Text(text = value, fontSize = 13.sp, fontFamily = FontFamily.Monospace)
    }
}

/** The name a person will read for a network. */
private fun labelOf(row: NetworkRow): String {
    val transport = row.transports.joinToString("/").ifEmpty { "?" }
    val card = row.subscriptionId?.let { "卡$it" } ?: "无卡"
    return "$transport/$card/网络${row.id}"
}

/** Start the tunnel. The system asks the person first. */
private fun startTunnelService(context: Context, target: String) {
    val intent = Intent(context, CaptureTunnelService::class.java).apply {
        action = CaptureTunnelService.ACTION_START
        putExtra(CaptureTunnelService.EXTRA_TARGET, target)
        putExtra(CaptureTunnelService.EXTRA_LABEL, target)
    }
    ContextCompat.startForegroundService(context, intent)
}

/** Start the gateway. The system has asked the person already. */
private fun startGatewayService(context: Context) {
    val intent = Intent(context, GatewayTunnelService::class.java).apply {
        action = GatewayTunnelService.ACTION_START
    }
    ContextCompat.startForegroundService(context, intent)
}

/** Put the gateway down. */
private fun killGatewayFlow(context: Context, key: String) {
    val intent = Intent(context, GatewayTunnelService::class.java).apply {
        action = GatewayTunnelService.ACTION_KILL
        putExtra(GatewayTunnelService.EXTRA_FLOW_KEY, key)
    }
    runCatching { context.startService(intent) }
}

private fun stopGatewayService(context: Context) {
    val intent = Intent(context, GatewayTunnelService::class.java).apply {
        action = GatewayTunnelService.ACTION_STOP
    }
    runCatching { context.startService(intent) }
}

/** Put the tunnel down. */
private fun stopTunnelService(context: Context) {
    val intent = Intent(context, CaptureTunnelService::class.java).apply {
        action = CaptureTunnelService.ACTION_STOP
    }
    runCatching { context.startService(intent) }
}

private const val KEY_MANUAL_CARDS = "manual_cards"
