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
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExecutorCoroutineDispatcher
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.util.concurrent.Executors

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
        /** WP15: terminate one flow, not the app behind it. */
        const val ACTION_KILL = "com.sdpong.proxiroute.gateway.KILL"
        const val EXTRA_FLOW_KEY = "flowKey"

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

        /**
         * How long the flow waits for the network of a card before it goes
         * out by the network the machine uses on its own.
         *
         * The machine hands the network of a card over late: with the tunnel
         * up, a request that is answered at once while no tunnel is running
         * takes twenty seconds to be answered with one. Counting the tries
         * instead of the time fell back three tries too early — the network
         * of the card was on its way and the flow had already given up on it.
         */
        private const val CARD_WAIT_MS = 45_000L

        @Volatile
        var running: Boolean = false
            private set
    }

    /**
     * Where the work of the gateway happens.
     *
     * The exception handler is the important part: a failure inside a flow
     * is the failure of that flow and nobody else's. Without a handler the
     * failure of a coroutine ends the process, and the gateway goes down
     * with the machine's whole traffic on it — for one closed socket, which
     * is the most ordinary thing that can happen to a connection.
     */
    private val failureHandler = CoroutineExceptionHandler { _, failure ->
        GatewaySettings.note(
            "网关里出了一件事：${failure.javaClass.simpleName} ${failure.message ?: ""}"
        )
    }

    /**
     * The work that runs the tunnel itself.
     *
     * The reader of the tunnel and the sweep of the flows must always get a
     * thread. Flow sockets block in reads of their own, so they run on
     * [flowDispatcher] and never share this pool.
     */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO + failureHandler)
    private var reader: Job? = null
    private var tunnel: ParcelFileDescriptor? = null
    private var table: FlowTable? = null
    private var writer: TunnelWriter? = null

    /** The scope and the pool of the flows of the current tunnel. */
    private var flowScope: CoroutineScope? = null
    private var flowDispatcher: ExecutorCoroutineDispatcher? = null

    /** The network the machine used on its own, before the tunnel was up. */
    private var machineDefault: Network? = null

    private val resolver by lazy { UidResolver(this) }

    /** The networks of the cards, asked for by the card they belong to. */
    private val cards by lazy { CardNetworks(this) { text -> GatewaySettings.note(text) } }

    /** When the network of a card was asked for, so the wait can be counted. */
    private val cardAskedAt = java.util.concurrent.ConcurrentHashMap<Int, Long>()

    /** The cards whose network has already been asked for. */
    private val cardAsked = java.util.concurrent.ConcurrentHashMap.newKeySet<Int>()

    /**
     * Ask for the network of a card, and wait for it.
     *
     * Asking once is enough: the request stays alive, and the machine calls
     * back when the network comes.
     */
    private fun askForCard(card: Int) {
        if (!cardAsked.add(card)) return
        cardAskedAt.putIfAbsent(card, System.currentTimeMillis())
        scope.launch {
            val network = cards.await(card, CARD_WAIT_MS)
            GatewaySettings.note(
                if (network == null) "卡 $card 的网还没起来" else "卡 $card 的网拿到了"
            )
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_KILL) {
            val key = intent.getStringExtra(EXTRA_FLOW_KEY)
            if (key != null) table?.killFlow(key)
            return START_NOT_STICKY
        }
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
        // Flow sockets block in reads of their own. Closing the flows above
        // wakes them; cancelling the session takes away the ones that have
        // not become a flow yet.
        flowScope?.cancel()
        flowScope = null
        runCatching { flowDispatcher?.close() }
        flowDispatcher = null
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
        // 机器自己用的那张网，要在隧道开起来之前记下来：
        // 隧道开着的时候再问，问来的是隧道自己
        machineDefault = runCatching {
            (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).activeNetwork
        }.getOrNull()

        // Only give the tunnel an IPv6 address and route when the network
        // under it can carry IPv6. Advertising IPv6 on an IPv4-only network
        // makes clients try IPv6 first and wait for a connect that can never
        // succeed before they fall back to IPv4.
        val ipv6 = hasIpv6DefaultRoute(machineDefault)

        val builder = Builder()
            .setSession("ProxiRoute 网关")
            .setMtu(MTU)
            .addAddress(TUN_ADDRESS, TUN_PREFIX)
            .addRoute("0.0.0.0", 0)
        if (ipv6) {
            builder.addAddress(TUN_ADDRESS_V6, TUN_PREFIX_V6)
            builder.addRoute("::", 0)
        }
        GatewaySettings.note(if (ipv6) "隧道 IPv6：开" else "隧道 IPv6：底下没有 IPv6，不开")

        // WP15: advertise the resolver(s) of the network under the tunnel so
        // the system sends DNS queries into the tunnel. Without a DNS server
        // here the resolver uses the underlying network directly and the
        // policy in UdpFlow never sees a query.
        val dnsServers = tunnelDnsServers()
        var ads = 0
        for (address in dnsServers) {
            runCatching { builder.addDnsServer(address) }
                .onSuccess { ads++ }
                .onFailure { GatewaySettings.note("通告 DNS 失败：${it.message}") }
        }
        GatewaySettings.note("隧道 DNS：$ads 个")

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

        // Every flow socket blocks in a read of its own. A pool of its own,
        // larger than the default IO pool, keeps those reads from starving
        // the reader of the tunnel and the sweep that lets quiet flows go.
        // Everything that belongs to this tunnel lives in one session and
        // is cancelled together when the tunnel is put down.
        val dispatcher = Executors.newCachedThreadPool { runnable ->
            Thread(runnable, "gateway-flow").apply { isDaemon = true }
        }.asCoroutineDispatcher()
        val session = CoroutineScope(SupervisorJob() + dispatcher + failureHandler)
        flowDispatcher = dispatcher
        flowScope = session

        // 网关开着的时候，人随时可能给一个程序指一张卡。
        //
        // 指到的卡要马上去要：那张网要一会儿才来（隧道开着的时候尤其慢），
        // 等它来了再走这条流，比让流在那儿干等着强。
        session.launch {
            GatewaySettings.config.collect { config ->
                config.cards.forEach { card -> askForCard(card) }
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
            scope = session,
            ownerOf = { packet -> ownerOf(packet) },
            decide = { packet, owner -> decide(packet, owner) },
            choiceOf = { GatewaySettings.config.value.choice },
            dnsPolicyOf = { GatewaySettings.config.value.dnsPolicy },
            onNote = { text -> GatewaySettings.note(text) }
        )
        table = flowTable

        // the flows the window shows
        session.launch {
            flowTable.records.collect { records ->
                GatewaySettings.setFlows(records)
            }
        }
        // the flows that go quiet are let go
        session.launch {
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
                if (count < 0) break
                if (count == 0) continue
                val packet = IpPacket.parse(buffer.copyOf(count)) ?: continue
                flowTable.onPacket(packet)
            }
        } catch (failure: Throwable) {
            if (running) GatewaySettings.note("隧道断了：${failure.javaClass.simpleName}")
        } finally {
            // A tunnel that ended by itself must not leave its flows holding
            // sockets and threads: the next start needs both.
            if (running) {
                stopGateway()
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
     * Where the flow goes, as the rules say, and which card it leaves by.
     *
     * The rules are read by the engine that is the same one the macOS
     * version reads, so a rule means one thing in both.
     *
     * The card is a separate answer: a program that has been given a card
     * leaves by that card, whatever the rules say about the way out. The
     * card of the program is asked for before the rules are read, because
     * it does not change the way out, only the card it goes out by.
     */
    private fun decide(packet: IpPacket, owner: OwnerAnswer): FlowPlan {
        val config = GatewaySettings.config.value
        val packages = when (owner) {
            is OwnerAnswer.Known -> owner.packages
            else -> emptyList()
        }
        val card = AppCards.cardFor(config.appCards, packages)
        if (config.globalDirect) return FlowPlan(Exit.Direct, card)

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

        val exit = when (upstream) {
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
        if (card != null) {
            GatewaySettings.note("这条流走卡 $card（程序 ${packages.joinToString(",")}）")
        }
        return FlowPlan(exit, card)
    }

    /**
     * WP15: the resolver addresses of the network under the tunnel.
     *
     * The VPN advertises these as its DNS servers. Android then sends the
     * system resolver queries into the tunnel instead of straight out of the
     * underlying network, so UdpFlow sees the port 53 packets and applies
     * the DNS policy (system/excluded keep the original resolver, a forward
     * decision asks the configured upstream resolver).
     */
    private fun tunnelDnsServers(): List<InetAddress> {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val seen4 = LinkedHashMap<String, InetAddress>()
        val seen6 = LinkedHashMap<String, InetAddress>()
        fun add(network: Network?) {
            if (network == null) return
            val properties = runCatching { manager.getLinkProperties(network) }.getOrNull() ?: return
            for (address in properties.dnsServers) {
                if (address.isAnyLocalAddress || address.isLoopbackAddress) continue
                val key = address.hostAddress ?: continue
                val target = if (address.address.size == 4) seen4 else seen6
                if (!target.containsKey(key)) target[key] = address
            }
        }
        add(machineDefault)
        if (seen4.isEmpty() && seen6.isEmpty()) {
            val all = runCatching { manager.allNetworks.toList() }.getOrElse { emptyList() }
            all.filter { isUnderlying(it) }.forEach { add(it) }
        }
        if (seen4.isEmpty() && seen6.isEmpty()) {
            listOf("1.1.1.1", "8.8.8.8").forEach { host ->
                runCatching { InetAddress.getByName(host) }.getOrNull()?.let { address ->
                    seen4[address.hostAddress ?: host] = address
                }
            }
        }
        // Android 16+ lists IPv6 resolvers first; the gateway tunnel path is
        // IPv4-first for DNS, so advertise IPv4 resolvers when there are any
        // and fall back to IPv6 only when the network has no IPv4 resolver.
        val chosen = if (seen4.isNotEmpty()) seen4.values else seen6.values
        return chosen.take(4).toList()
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
                    cardAskedAt.remove(card)
                    return asked
                }
                // 要不来：机器不给这个 App 用这张卡的网（受限的网是别人的，
                // 绑上去会被机器拒绝），或者它只是来得慢。
                //
                // 等多久算数，不数试了几次：机器把一张卡的网络交出来是慢的，
                // 隧道开着的时候尤其慢。数次数会在它来的路上就放弃。
                val since = cardAskedAt.getOrPut(card) { System.currentTimeMillis() }
                val waited = System.currentTimeMillis() - since
                if (waited < CARD_WAIT_MS) return null
                if (cardAskedAt.remove(card) != null) {
                    GatewaySettings.note(
                        "卡 $card 的网等了 ${waited / 1000} 秒还没起来" +
                            "（这台机器不给这个 App 用这张卡），改走机器自己用的那张网"
                    )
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

    /** Whether this network has a default route for IPv6. */
    private fun hasIpv6DefaultRoute(network: Network?): Boolean {
        if (network == null) return false
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val properties = runCatching { manager.getLinkProperties(network) }.getOrNull()
            ?: return false
        return properties.routes.any { route ->
            route.destination.prefixLength == 0 && route.destination.address.address.size == 16
        }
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
