package com.sdpong.proxiroute.probe

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import com.sdpong.proxiroute.core.AppCards
import com.sdpong.proxiroute.core.CardNetworks
import com.sdpong.proxiroute.core.GatewaySettings
import com.sdpong.proxiroute.core.GatewayTunnelService
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.net.InetSocketAddress
import java.util.concurrent.TimeUnit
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
            ACTION_RUN_CARD_EGRESS -> runCardEgress(context)
            ACTION_RUN_REQUEST_TEST -> runRequestTest(context)
            ACTION_RUN_TUNNEL -> runTunnel(context, target)
            ACTION_STOP_TUNNEL -> stopTunnel(context)
            ACTION_SELF_TEST -> SelfTest.run(target)
            ACTION_DUMP -> dump(context)
            ACTION_EXPORT -> export(context)
            ACTION_GATEWAY -> startGateway(context)
            ACTION_SET_CARD -> setCard(context, intent)
            ACTION_SET_APP_CARD -> setAppCard(context, intent)
            ACTION_RUN_SUB_REQUEST -> runSubRequest(context, intent)
            ACTION_GATEWAY_STOP -> stopGateway(context)
            ACTION_CONNECT -> connectOut(intent)
            else -> ProbeRepository.note("不认识的命令：$action")
        }
    }

    /** The networks of the machine and the exit each of them has. */
    private fun runEgress(context: Context) {
        val pending = goAsync()
        // The work takes longer than a broadcast is allowed to take, so it
        // runs on its own. What it finds has to be written down as it goes:
        // a receiver whose process is gone when the work is done says nothing.
        ProbeLog.i("命令：测出口")
        CoroutineScope(Dispatchers.IO + handler).launch {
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
                            "卡=${row.subscriptionId ?: "未识别"} (${row.mappingSource}) " +
                            "平台说的卡=${row.subscriptionIds.joinToString(",").ifEmpty { "没说" }} " +
                            "可用=${if (row.isUnrestricted) "是" else "否（受限）"} → " +
                            "外部=${answer.egressAddress ?: "无"} 本地=${answer.localAddress ?: "无"}"
                    )
                }
                ProbeLog.i("命令：测出口 跑完")
                ProbeRepository.note("出口探测跑完")
            } catch (failure: Throwable) {
                ProbeLog.i("命令：测出口 出错了：${failure.javaClass.simpleName} ${failure.message}")
                ProbeRepository.note("出口探测出错：${failure.message}")
            } finally {
                runCatching { pending.finish() }
            }
        }
    }

    /**
     * The exit of every card, asked for by the card it belongs to.
     *
     * This is the way the gateway asks for a card: the network of the second
     * card cannot be tied to a socket as long as the app only looks at it, so
     * the app asks for it by the card and holds it.
     */
    private fun runCardEgress(context: Context) {
        val pending = goAsync()
        ProbeLog.i("命令：测卡出口")
        CoroutineScope(Dispatchers.IO + handler).launch {
            val cards = CardNetworks(context) { text -> ProbeLog.i(text) }
            try {
                val inventory = NetworkInventory(context)
                val probe = EgressProbe()
                inventory.sims().forEach { card ->
                    // 等的时间要短：一次广播的时限是六十秒，四张卡各等二十秒
                    // 就是一次超时，机器会把 App 杀掉，答案也就没了
                    val network = cards.await(card.subscriptionId, 6_000)
                    if (network == null) {
                        ProbeLog.i(
                            "卡${card.slotIndex + 1} 订阅${card.subscriptionId} " +
                                "${card.carrierName ?: "?"}：这张卡的网还没起来"
                        )
                        return@forEach
                    }
                    val answer = probe.probe(network, "卡${card.slotIndex + 1} 订阅${card.subscriptionId}")
                    ProbeLog.i(
                        "卡${card.slotIndex + 1} 订阅${card.subscriptionId} " +
                            "${card.carrierName ?: "?"} → " +
                            "外部=${answer.egressAddress ?: "无"} 本地=${answer.localAddress ?: "无"} " +
                            "(${answer.milliseconds}ms) ${answer.message}"
                    )
                }
                ProbeLog.i("命令：测卡出口 跑完")
            } catch (failure: Throwable) {
                ProbeLog.i("命令：测卡出口 出错了：${failure.javaClass.simpleName} ${failure.message}")
            } finally {
                runCatching { cards.close() }
                runCatching { pending.finish() }
            }
        }
    }

    /**
     * What the machine is willing to hand out, request by request.
     *
     * The question is not academic: a request that names a card has to come
     * back with that card's network, and one that does not may come back
     * with the wrong card's network.
     */
    private fun runRequestTest(context: Context) {
        val pending = goAsync()
        ProbeLog.i("命令：试要网")
        CoroutineScope(Dispatchers.IO + handler).launch {
            val manager = context.getSystemService(ConnectivityManager::class.java)
            try {
                val tests = listOf(
                    "只要蜂窝" to NetworkRequest.Builder()
                        .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR).build(),
                    "蜂窝+互联网" to NetworkRequest.Builder()
                        .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(),
                    "蜂窝+订阅3" to NetworkRequest.Builder()
                        .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                        .also { b -> runCatching { setSubscriptionIds?.invoke(b, setOf(3)) } }
                        .build()
                )
                for ((name, request) in tests) {
                    val got = java.util.concurrent.CountDownLatch(1)
                    var seen: Network? = null
                    val callback = object : ConnectivityManager.NetworkCallback() {
                        override fun onAvailable(network: Network) {
                            seen = network
                            got.countDown()
                        }

                        override fun onUnavailable() {
                            got.countDown()
                        }
                    }
                    val asked = runCatching { manager.requestNetwork(request, callback) }
                    if (asked.isFailure) {
                        ProbeLog.i("要网「$name」被拒：${asked.exceptionOrNull()?.message}")
                        continue
                    }
                    val arrived = got.await(20, TimeUnit.SECONDS)
                    ProbeLog.i(
                        "要网「$name」→ ${if (arrived && seen != null) "拿到了 ${NetworkId.of(seen!!)}" else "没有等到"}"
                    )
                    runCatching { manager.unregisterNetworkCallback(callback) }
                }
                ProbeLog.i("命令：试要网 跑完")
            } catch (failure: Throwable) {
                ProbeLog.i("命令：试要网 出错了：${failure.javaClass.simpleName} ${failure.message}")
            } finally {
                runCatching { pending.finish() }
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
                    "卡=${row.subscriptionId ?: "未识别"} (${row.mappingSource}) " +
                    "平台说的卡=${row.subscriptionIds.joinToString(",").ifEmpty { "没说" }} " +
                    "可用=${if (row.isUnrestricted) "是" else "否（受限）"}"
            )
        }
    }

    /** Write down everything that was seen. */
    private fun export(context: Context) {
        val pending = goAsync()
        CoroutineScope(Dispatchers.IO + handler).launch {
            try {
                val inventory = NetworkInventory(context)
                val file = ReportWriter.write(
                    context,
                    inventory.networks(),
                    inventory.sims(),
                    ProbeRepository.flows.value
                )
                ProbeLog.i("报告已写入：${file.absolutePath}")
            } catch (failure: Throwable) {
                ProbeLog.i("写报告出错：${failure.javaClass.simpleName} ${failure.message}")
            } finally {
                runCatching { pending.finish() }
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

    /** Say which card each way out leaves by. */
    private fun setCard(context: Context, intent: Intent) {
        val direct = intent.getStringExtra(EXTRA_CARD)?.toIntOrNull()
        val proxy = intent.getStringExtra(EXTRA_PROXY_CARD)?.toIntOrNull()
        val config = GatewaySettings.config.value
        GatewaySettings.setConfig(config.copy(directCard = direct, proxyCard = proxy))
        ProbeLog.i("命令：直连走卡 ${direct ?: "机器自己用的那张"}，代理走卡 ${proxy ?: "同直连"}")
    }

    /**
     * Say which card the traffic of a program leaves by.
     *
     * The setting is written down as well, so the window shows the same
     * thing the next time it is opened.
     */
    private fun setAppCard(context: Context, intent: Intent) {
        val pkg = intent.getStringExtra(EXTRA_PACKAGE)?.trim()
        val card = intent.getStringExtra(EXTRA_CARD)?.toIntOrNull()
        if (pkg.isNullOrEmpty() || card == null) {
            ProbeLog.i("命令：指定程序的卡 要包名和卡号")
            return
        }
        val config = GatewaySettings.config.value
        val cards = LinkedHashMap(config.appCards)
        cards[pkg] = card
        GatewaySettings.setConfig(config.copy(appCards = cards))
        // 写进窗口读的那份设置里：下次打开窗口看到的是同一件事
        context.getSharedPreferences("gateway", Context.MODE_PRIVATE).edit()
            .putString("app_cards", AppCards.write(cards).joinToString("\n"))
            .apply()
        ProbeLog.i("命令：${pkg} 的流量走卡 $card")
    }

    /**
     * Ask the machine for the network of one card, in every way it can be
     * asked for.
     *
     * The answer is what tells us whether the second card is a card we may
     * use or a card we may only look at.
     *
     * One shape per broadcast: a broadcast that runs for a minute and a half
     * is a broadcast the machine kills the app for, and then there is no
     * answer at all. The shape is picked with `--es shape N`, and without it
     * all of them are tried, which is only safe in the app itself.
     */
    private fun runSubRequest(context: Context, intent: Intent) {
        val pending = goAsync()
        val subscription = intent.getStringExtra(EXTRA_SUBSCRIPTION)?.toIntOrNull() ?: 3
        val shape = intent.getStringExtra(EXTRA_SHAPE)?.toIntOrNull() ?: -1
        ProbeLog.i("命令：试要订阅 $subscription 的网${if (shape >= 0) "（姿势 $shape）" else ""}")
        CoroutineScope(Dispatchers.IO + handler).launch {
            try {
                val probe = SubRequestProbe(context)
                probe.run(subscription, shape).forEach { attempt ->
                    ProbeLog.i("订阅 $subscription 「${attempt.name}」→ ${attempt.answer}")
                }
                ProbeLog.i("命令：试要网 跑完")
            } catch (failure: Throwable) {
                ProbeLog.i("命令：试要网 出错了：${failure.javaClass.simpleName} ${failure.message}")
            } finally {
                runCatching { pending.finish() }
            }
        }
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
        /**
         * 探针的活干砸了也不能把 App 打死：探针是来看机器的，
         * 不是来看自己崩的。
         */
        private val handler = CoroutineExceptionHandler { _, failure ->
            ProbeLog.i("探针里出了一件事：${failure.javaClass.simpleName} ${failure.message ?: ""}")
        }

        /** The platform has a way of naming the card in a request from Android 15. */
        private val setSubscriptionIds: java.lang.reflect.Method? by lazy {
            runCatching {
                NetworkRequest.Builder::class.java.getMethod("setSubscriptionIds", Set::class.java)
            }.getOrNull()
        }

        const val ACTION_RUN_EGRESS = "com.sdpong.proxiroute.probe.RUN_EGRESS"
        const val ACTION_RUN_CARD_EGRESS = "com.sdpong.proxiroute.probe.RUN_CARD_EGRESS"
        const val ACTION_RUN_REQUEST_TEST = "com.sdpong.proxiroute.probe.RUN_REQUEST_TEST"
        const val ACTION_RUN_TUNNEL = "com.sdpong.proxiroute.probe.RUN_TUNNEL"
        const val ACTION_STOP_TUNNEL = "com.sdpong.proxiroute.probe.STOP_TUNNEL"
        const val ACTION_SELF_TEST = "com.sdpong.proxiroute.probe.SELF_TEST"
        const val ACTION_DUMP = "com.sdpong.proxiroute.probe.DUMP"
        const val ACTION_EXPORT = "com.sdpong.proxiroute.probe.EXPORT"
        const val ACTION_GATEWAY = "com.sdpong.proxiroute.probe.GATEWAY"
        const val ACTION_SET_CARD = "com.sdpong.proxiroute.probe.SET_CARD"
        const val ACTION_SET_APP_CARD = "com.sdpong.proxiroute.probe.SET_APP_CARD"
        const val ACTION_RUN_SUB_REQUEST = "com.sdpong.proxiroute.probe.RUN_SUB_REQUEST"
        const val EXTRA_CARD = "card"
        const val EXTRA_PACKAGE = "pkg"
        const val EXTRA_SUBSCRIPTION = "sub"
        const val EXTRA_SHAPE = "shape"
        const val EXTRA_PROXY_CARD = "proxyCard"
        const val ACTION_GATEWAY_STOP = "com.sdpong.proxiroute.probe.GATEWAY_STOP"
        const val ACTION_CONNECT = "com.sdpong.proxiroute.probe.CONNECT"
        const val EXTRA_HOST = "host"
        const val EXTRA_PORT = "port"
        const val EXTRA_PAYLOAD = "payload"
        const val EXTRA_TARGET = "target"
    }
}
