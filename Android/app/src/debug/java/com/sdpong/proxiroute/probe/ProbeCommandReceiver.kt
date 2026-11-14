package com.sdpong.proxiroute.probe

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.VpnService
import com.sdpong.proxiroute.core.GatewayTunnelService
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.net.InetSocketAddress
import java.net.Socket

/**
 * A way to drive the probe from a computer.
 *
 * The screen is the way a person runs the probe. This is the way a person at
 * a computer runs it: the phone is on the table, the laptop has the cable,
 * and the acceptance steps are commands that can be repeated.
 *
 * It only exists in the debug build. The release build has no way to be
 * told what to do from outside.
 *
 *   adb shell am broadcast -n com.sdpong.proxiroute/.probe.ProbeCommandReceiver \
 *       -a com.sdpong.proxiroute.probe.RUN_EGRESS
 *   adb shell am broadcast -n com.sdpong.proxiroute/.probe.ProbeCommandReceiver \
 *       -a com.sdpong.proxiroute.probe.RUN_TUNNEL --es target 1.1.1.1
 *   adb shell am broadcast -n com.sdpong.proxiroute/.probe.ProbeCommandReceiver \
 *       -a com.sdpong.proxiroute.probe.SELF_TEST --es target 1.1.1.1
 *   adb shell am broadcast -n com.sdpong.proxiroute/.probe.ProbeCommandReceiver \
 *       -a com.sdpong.proxiroute.probe.STOP_TUNNEL
 *
 * What it found is in the log:
 *
 *   adb logcat -d -s ProxiRouteProbe
 */
class ProbeCommandReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val target = intent.getStringExtra(EXTRA_TARGET) ?: CaptureTunnelService.DEFAULT_TARGET

        when (action) {
            ACTION_RUN_EGRESS -> runEgress(context)
            ACTION_RUN_TUNNEL -> runTunnel(context, target)
            ACTION_STOP_TUNNEL -> stopTunnel(context)
            ACTION_SELF_TEST -> SelfTest.run(target)
            ACTION_DUMP -> dump(context)
            ACTION_EXPORT -> export(context)
            ACTION_GATEWAY -> startGateway(context)
            ACTION_GATEWAY_STOP -> stopGateway(context)
            ACTION_CONNECT -> connectOut(intent)
            else -> ProbeRepository.note("不认识的命令：$action")
        }
    }

    /** The networks of the machine and the exit each of them has. */
    private fun runEgress(context: Context) {
        val pending = goAsync()
        CoroutineScope(Dispatchers.IO).launch {
            try {
                val inventory = NetworkInventory(context)
                inventory.sims().forEach { card ->
                    ProbeLog.i(
                        "卡${card.slotIndex + 1} 订阅=${card.subscriptionId} " +
                            "运营商=${card.carrierName ?: "?"} " +
                            "数据网络=${card.dataNetwork?.let { NetworkId.of(it) } ?: "取不到"} (${card.mappingSource})"
                    )
                }
                val probe = EgressProbe()
                inventory.networks().forEach { row ->
                    val answer = probe.probe(row.network, "网络${row.id} ${row.transports.joinToString("/")}")
                    ProbeLog.i(
                        "网络${row.id} 传输=${row.transports.joinToString("/")} " +
                            "接口=${row.interfaceName ?: "?"} 地址=${row.addresses.joinToString(",")} " +
                            "卡=${row.subscriptionId ?: "未识别"} (${row.mappingSource}) → " +
                            "外部=${answer.egressAddress ?: "无"} 本地=${answer.localAddress ?: "无"}"
                    )
                }
                ProbeRepository.note("出口探测跑完")
            } finally {
                pending.finish()
            }
        }
    }

    /** The tunnel up. The system asks the person first, unless the person
     *  already said yes in the settings of the system. */
    private fun runTunnel(context: Context, target: String) {
        if (VpnService.prepare(context) != null) {
            ProbeRepository.note("还没有隧道授权：请在手机上一键同意，或用 appops 允许")
            return
        }
        val service = Intent(context, CaptureTunnelService::class.java).apply {
            action = CaptureTunnelService.ACTION_START
            putExtra(CaptureTunnelService.EXTRA_TARGET, target)
            putExtra(CaptureTunnelService.EXTRA_LABEL, target)
        }
        ContextCompat.startForegroundService(context, service)
        ProbeRepository.note("命令：开隧道，目标 $target")
    }

    private fun stopTunnel(context: Context) {
        val service = Intent(context, CaptureTunnelService::class.java).apply {
            action = CaptureTunnelService.ACTION_STOP
        }
        runCatching { context.startService(service) }
        ProbeRepository.note("命令：停隧道")
    }

    /** What the machine has right now, in words. */
    private fun dump(context: Context) {
        val inventory = NetworkInventory(context)
        ProbeRepository.note("平台 ${inventory.platform()}")
        ProbeRepository.note("网络 ${inventory.networks().size} 个，卡 ${inventory.sims().size} 张")
        inventory.networks().forEach { row ->
            ProbeLog.i(
                "网络${row.id} 传输=${row.transports.joinToString("/")} " +
                    "接口=${row.interfaceName ?: "?"} 地址=${row.addresses.joinToString(",")} " +
                    "卡=${row.subscriptionId ?: "未识别"} (${row.mappingSource})"
            )
        }
    }

    /** Write down everything that was seen. */
    private fun export(context: Context) {
        val pending = goAsync()
        CoroutineScope(Dispatchers.IO).launch {
            try {
                val inventory = NetworkInventory(context)
                val file = ReportWriter.write(
                    context,
                    inventory.networks(),
                    inventory.sims(),
                    ProbeRepository.flows.value
                )
                ProbeLog.i("报告已写入：${file.absolutePath}")
            } finally {
                pending.finish()
            }
        }
    }

    /**
     * Open a connection from this app, which is the app that runs the
     * tunnel: the traffic goes into the tunnel and comes back out through
     * it, and the other end says what it received.
     */
    private fun connectOut(intent: Intent) {
        val host = intent.getStringExtra(EXTRA_HOST) ?: return
        val port = intent.getStringExtra(EXTRA_PORT)?.toIntOrNull() ?: return
        val payload = intent.getStringExtra(EXTRA_PAYLOAD) ?: "hello"
        Thread {
            val outcome = runCatching {
                Socket().use { socket ->
                    socket.connect(InetSocketAddress(host, port), 5000)
                    socket.getOutputStream().apply {
                        write(payload.toByteArray())
                        flush()
                    }
                    socket.getInputStream().let { stream ->
                        val buffer = ByteArray(64)
                        val count = stream.read(buffer)
                        if (count > 0) buffer.copyOf(count) else ByteArray(0)
                    }
                }
            }
            ProbeLog.i(
                if (outcome.isSuccess) {
                    "连上了 $host:$port，对端回的是：${String(outcome.getOrNull() ?: ByteArray(0))}"
                } else {
                    "连不上 $host:$port：${outcome.exceptionOrNull()?.message}"
                }
            )
        }.start()
    }

    /** Open the gateway. */
    private fun startGateway(context: Context) {
        if (VpnService.prepare(context) != null) {
            ProbeRepository.note("还没有隧道授权：用 appops 允许 ACTIVATE_VPN")
            return
        }
        val service = Intent(context, GatewayTunnelService::class.java).apply {
            action = GatewayTunnelService.ACTION_START
        }
        ContextCompat.startForegroundService(context, service)
        ProbeRepository.note("命令：开网关")
    }

    /** Put the gateway down. */
    private fun stopGateway(context: Context) {
        val service = Intent(context, GatewayTunnelService::class.java).apply {
            action = GatewayTunnelService.ACTION_STOP
        }
        runCatching { context.startService(service) }
        ProbeRepository.note("命令：关网关")
    }

    companion object {
        const val ACTION_RUN_EGRESS = "com.sdpong.proxiroute.probe.RUN_EGRESS"
        const val ACTION_RUN_TUNNEL = "com.sdpong.proxiroute.probe.RUN_TUNNEL"
        const val ACTION_STOP_TUNNEL = "com.sdpong.proxiroute.probe.STOP_TUNNEL"
        const val ACTION_SELF_TEST = "com.sdpong.proxiroute.probe.SELF_TEST"
        const val ACTION_DUMP = "com.sdpong.proxiroute.probe.DUMP"
        const val ACTION_EXPORT = "com.sdpong.proxiroute.probe.EXPORT"
        const val ACTION_GATEWAY = "com.sdpong.proxiroute.probe.GATEWAY"
        const val ACTION_GATEWAY_STOP = "com.sdpong.proxiroute.probe.GATEWAY_STOP"
        const val ACTION_CONNECT = "com.sdpong.proxiroute.probe.CONNECT"
        const val EXTRA_HOST = "host"
        const val EXTRA_PORT = "port"
        const val EXTRA_PAYLOAD = "payload"
        const val EXTRA_TARGET = "target"
    }
}
