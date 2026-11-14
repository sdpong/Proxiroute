package com.sdpong.proxiroute.core

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import androidx.core.app.NotificationCompat
import com.sdpong.proxiroute.MainActivity
import com.sdpong.proxiroute.R
import com.sdpong.proxiroute.engine.FlowOwner
import com.sdpong.proxiroute.engine.FlowProtocol
import com.sdpong.proxiroute.engine.FlowTarget
import com.sdpong.proxiroute.engine.ProxyRuleEngine
import com.sdpong.proxiroute.engine.RuleUpstream
import com.sdpong.proxiroute.packet.IpPacket
import com.sdpong.proxiroute.probe.NetworkId
import com.sdpong.proxiroute.probe.OwnerAnswer
import com.sdpong.proxiroute.probe.UidResolver
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.InetSocketAddress

/**
 * The gateway.
 *
 * The machine hands over its traffic to this service, and the service hands
 * it back after it has been carried out the way the rules say. What happens
 * in between is:
 *
 *   1. the packet is read out of the tunnel and taken apart;
 *   2. the flow it belongs to is found, or started;
 *   3. the machine is asked who owns the flow, and the rules are read;
 *   4. the flow leaves by the card the choice names, straight out or through
 *      a proxy server;
 *   5. the answer is put back into the tunnel, in packets the client will
 *      accept.
 *
 * The fourth step is the one that has two cards in it: the traffic of the
 * machine goes into the tunnel, and the traffic that goes out has to leave
 * by a card of its own.
 */
class GatewayTunnelService : VpnService() {

    companion object {
        const val ACTION_START = "com.sdpong.proxiroute.gateway.START"
        const val ACTION_STOP = "com.sdpong.proxiroute.gateway.STOP"

        private const val NOTIFICATION_ID = 4202
        private const val CHANNEL_ID = "gateway"

        private const val TUN_ADDRESS = "10.77.0.2"
        private const val TUN_PREFIX = 32
        private const val TUN_ADDRESS_V6 = "fd00:77::2"
        private const val TUN_PREFIX_V6 = 128
        private const val MTU = 1500
        private const val BUFFER_SIZE = 32 * 1024

        private const val PROTOCOL_TCP = 6
        private const val PROTOCOL_UDP = 17
        private const val SWEEP_MILLIS = 15_000L

        /** How many times a card is asked for before the flow gives up on it. */
        private const val CARD_MISSES_BEFORE_FALLBACK = 3

        @Volatile
        var running: Boolean = false
            private set
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var reader: Job? = null
    private var tunnel: ParcelFileDescriptor? = null
    private var table: FlowTable? = null
    private var writer: TunnelWriter? = null

    /** The network the machine used on its own, before the tunnel was up. */
    private var machineDefault: Network? = null

    private val resolver by lazy { UidResolver(this) }

    /** The networks of the cards, asked for by the card they belong to. */
    private val cards by lazy { CardNetworks(this) { text -> GatewaySettings.note(text) } }

    /** How many times a card was asked for and did not come. */
    private val cardMisses = java.util.concurrent.ConcurrentHashMap<Int, Int>()

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopGateway()
            return START_NOT_STICKY
        }
        if (running) return START_NOT_STICKY

        startInForeground()
        running = true
        GatewaySettings.setRunning(true)
        GatewaySettings.note("网关开了")
        reader = scope.launch { runTunnel() }
        return START_STICKY
    }

    override fun onDestroy() {
        stopGateway()
        super.onDestroy()
    }

    override fun onRevoke() {
        GatewaySettings.note("系统把隧道的授权收走了")
        stopGateway()
        super.onRevoke()
    }

    /** Put the tunnel down and let the machine have its network back. */
    private fun stopGateway() {
        running = false
        reader?.cancel()
        reader = null
        table?.closeAll()
        table = null
        writer?.close()
        writer = null
        runCatching { tunnel?.close() }
        tunnel = null
        runCatching { cards.close() }
        GatewaySettings.setRunning(false)
        GatewaySettings.setFlows(emptyList())
        GatewaySettings.note("网关关了")
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /** The long wait at the device, reading and carrying. */
    private suspend fun runTunnel() {
        val builder = Builder()
            .setSession("ProxiRoute 网关")
            .setMtu(MTU)
            .addAddress(TUN_ADDRESS, TUN_PREFIX)
            .addRoute("0.0.0.0", 0)
            .addAddress(TUN_ADDRESS_V6, TUN_PREFIX_V6)
            .addRoute("::", 0)

        // 机器自己用的那张网，要在隧道开起来之前记下来：
        // 隧道开着的时候再问，问来的是隧道自己
        machineDefault = runCatching {
            (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).activeNetwork
        }.getOrNull()

        val descriptor = try {
            builder.establish()
        } catch (failure: Throwable) {
            null
        }
        if (descriptor == null) {
            GatewaySettings.note("隧道建立失败：系统拒绝了")
            running = false
            GatewaySettings.setRunning(false)
            stopSelf()
            return
        }
        tunnel = descriptor

        // the platform asks what is under the tunnel; without this the tunnel
        // is the only network of the machine
        val under = underlyingNetworks()
        runCatching { setUnderlyingNetworks(under) }
            .onFailure { GatewaySettings.note("说不了隧道下面是哪些网：${it.message}") }
        GatewaySettings.note("隧道下面：${under.map { NetworkId.of(it) }.joinToString(",")}")

        // the cards the person has named are asked for right away: the
        // network of a card takes a moment to come, and the traffic that
        // leaves by that card has to find it waiting
        GatewaySettings.config.value.cards.forEach { card ->
            scope.launch {
                val network = cards.networkFor(card)
                GatewaySettings.note(
                    if (network == null) "卡 $card 的网还没起来" else "卡 $card 的网拿到了"
                )
            }
        }

        val out = TunnelWriter(FileOutputStream(descriptor.fileDescriptor))
        writer = out

        val opener = EgressOpener(
            source = MachineNetworks(),
            protect = { socket -> protect(socket) },
            protectDatagram = { socket -> protect(socket) },
            onNote = { text -> GatewaySettings.note(text) }
        )

        val flowTable = FlowTable(
            writer = out,
            opener = opener,
            scope = scope,
            ownerOf = { packet -> ownerOf(packet) },
            decide = { packet, owner -> decide(packet, owner) },
            choiceOf = { GatewaySettings.config.value.choice },
            nameserverOf = { GatewaySettings.config.value.nameserver },
            onNote = { text -> GatewaySettings.note(text) }
        )
        table = flowTable

        // the flows the window shows
        scope.launch {
            flowTable.records.collect { records ->
                GatewaySettings.setFlows(records)
            }
        }
        // the flows that go quiet are let go
        scope.launch {
            while (isActive) {
                delay(SWEEP_MILLIS)
                flowTable.sweep()
            }
        }

        GatewaySettings.note("隧道就绪")

        val input = FileInputStream(descriptor.fileDescriptor)
        val buffer = ByteArray(BUFFER_SIZE)
        try {
            while (running && scope.isActive) {
                val count = input.read(buffer)
                if (count <= 0) continue
                val packet = IpPacket.parse(buffer.copyOf(count)) ?: continue
                flowTable.onPacket(packet)
            }
        } catch (failure: Throwable) {
            if (running) GatewaySettings.note("隧道断了：${failure.javaClass.simpleName}")
        } finally {
            if (running) {
                running = false
                GatewaySettings.setRunning(false)
            }
        }
    }

    /**
     * Who opened the connection.
     *
     * The machine knows, but it only tells the app that runs the tunnel, and
     * only sometimes. The answer that says "I do not know" is kept apart
     * from the answer that says "I will not tell you": the first one is a
     * gap in the rules, the second one means the tunnel is not the active
     * one.
     */
    private fun ownerOf(packet: IpPacket): OwnerAnswer {
        val local = InetSocketAddress(packet.sourceAddress, packet.sourcePort)
        val remote = InetSocketAddress(packet.destinationAddress, packet.destinationPort)
        val protocol = if (packet.isTcp) PROTOCOL_TCP else PROTOCOL_UDP
        return resolver.resolve(protocol, local, remote)
    }

    /**
     * Where the flow goes, as the rules say.
     *
     * The rules are read by the engine that is the same one the macOS
     * version reads, so a rule means one thing in both.
     */
    private fun decide(packet: IpPacket, owner: OwnerAnswer): Exit {
        val config = GatewaySettings.config.value
        if (config.globalDirect) return Exit.Direct

        val target = FlowTarget(
            address = packet.destinationAddress.hostAddress,
            port = packet.destinationPort,
            transport = if (packet.isTcp) FlowProtocol.TCP else FlowProtocol.UDP,
            owner = when (owner) {
                is OwnerAnswer.Known -> FlowOwner(owner.uid, owner.packages)
                else -> null
            }
        )
        val decision = ProxyRuleEngine.decide(config.rules, target, config.proxies, config.chains)
        val upstream = decision.upstream
        decision.note?.let { GatewaySettings.note(it) }

        return when (upstream) {
            is RuleUpstream.Direct -> Exit.Direct
            is RuleUpstream.Blocked -> Exit.Blocked
            is RuleUpstream.Proxy -> {
                if (!packet.isTcp) {
                    // a datagram cannot go through a proxy that carries
                    // streams; it goes straight out, as the macOS version
                    // does for a chain
                    Exit.Direct
                } else {
                    Exit.Proxy(
                        host = upstream.endpoint.host,
                        port = upstream.endpoint.port,
                        type = upstream.endpoint.type,
                        username = upstream.endpoint.username,
                        password = upstream.endpoint.password
                    )
                }
            }
            is RuleUpstream.Chain -> {
                val first = upstream.hops.firstOrNull()
                if (first == null || !packet.isTcp) {
                    Exit.Direct
                } else {
                    GatewaySettings.note(
                        "链 ${decision.action ?: ""} 只走了第一跳 ${first.host}:${first.port}"
                    )
                    Exit.Proxy(
                        host = first.host,
                        port = first.port,
                        type = first.type,
                        username = first.username,
                        password = first.password
                    )
                }
            }
        }
    }

    /**
     * The networks under the tunnel: everything that is not the tunnel.
     *
     * Only the ones this app may use are named. A network that is restricted
     * belongs to somebody else, and naming it here makes the machine treat
     * the whole list as unusable.
     */
    private fun underlyingNetworks(): Array<Network> {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val all = runCatching { manager.allNetworks.toList() }.getOrElse { emptyList() }
        return all.filter { network ->
            val capabilities = runCatching { manager.getNetworkCapabilities(network) }.getOrNull()
            val isVpn = capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
            !isVpn && isUsable(network)
        }.toTypedArray()
    }

    /**
     * The networks of the machine, found again every time.
     *
     * The number that names a network changes when the network of the
     * machine is rebuilt, so the network is looked up by the number that
     * does not change, and it is looked up again every time a socket is
     * opened rather than remembered.
     */
    private inner class MachineNetworks : EgressNetworkSource {
        override fun network(card: Int?): Network? {
            val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val all = runCatching { manager.allNetworks.toList() }.getOrElse { emptyList() }
            if (card != null) {
                // 这张卡的网络是问机器要来的：要来的那张才是这个 App 能绑的
                val asked = cards.networkFor(card)
                if (asked != null) {
                    cardMisses.remove(card)
                    return asked
                }
                // 要不来：机器不给这个 App 用这张卡的网（受限的网是别人的，
                // 绑上去会被机器拒绝）。等几次，等不来就改走机器自己用的
                // 那张网，并把这件事说清楚 —— 悄悄换一张卡是最糟的做法。
                val misses = (cardMisses[card] ?: 0) + 1
                cardMisses[card] = misses
                if (misses < CARD_MISSES_BEFORE_FALLBACK) return null
                if (cardMisses.remove(card) != null) {
                    GatewaySettings.note("卡 $card 的网机器不给这个 App 用（受限），改走机器自己用的那张网")
                }
            }
            // 机器自己用的那张网：开隧道之前记下的那张。
            //
            // 它得在开隧道之前记：隧道开着的时候问机器要它要来的
            // 是隧道自己。
            val remembered = all.firstOrNull { it == machineDefault }
            if (remembered != null) return remembered
            // 那张网已经没了（飞行模式、卡拔了），换一张还在的。
            //
            // 只能换一张这 App 真的能用的：运营商的信令网（IMS）
            // 和别的 App 的网是受限的，socket 绑上去会被机器拒绝。
            return all.firstOrNull { isUnderlying(it) && isUsable(it) }
        }

        override fun describe(network: Network): String = NetworkId.of(network).toString()
    }

    /** Whether this network is under the tunnel rather than the tunnel. */
    private fun isUnderlying(network: Network): Boolean {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val capabilities = runCatching { manager.getNetworkCapabilities(network) }.getOrNull()
        return capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) != true
    }

    /**
     * Whether a socket may be tied to this network.
     *
     * The machine refuses a socket that is tied to a network that belongs to
     * somebody else: the signalling network of the carrier, or the data of
     * the other card when this app has no business there. A network that is
     * marked as unrestricted and carries the internet is ours to use.
     */
    private fun isUsable(network: Network): Boolean {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val capabilities = runCatching { manager.getNetworkCapabilities(network) }.getOrNull()
            ?: return false
        return capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED) &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    /** The notification the system shows while the gateway is up. */
    private fun startInForeground() {
        val manager = getSystemService(NotificationManager::class.java)
        if (manager != null) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                getString(R.string.gateway_channel_name),
                NotificationManager.IMPORTANCE_LOW
            )
            channel.description = getString(R.string.gateway_channel_description)
            manager.createNotificationChannel(channel)
        }

        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(getString(R.string.gateway_notification_title))
            .setContentText(getString(R.string.gateway_notification_text))
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(
                PendingIntent.getActivity(
                    this,
                    0,
                    Intent(this, MainActivity::class.java),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
            )
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            } else {
                0
            }
            startForeground(NOTIFICATION_ID, notification, type)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }
}
