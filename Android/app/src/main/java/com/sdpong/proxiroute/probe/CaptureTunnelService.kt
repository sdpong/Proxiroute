package com.sdpong.proxiroute.probe

import android.app.Notification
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
import com.sdpong.proxiroute.R
import java.io.FileInputStream
import java.net.InetAddress
import java.net.InetSocketAddress

/**
 * A tunnel that looks and does not carry.
 *
 * The probe needs to see the traffic of the machine and ask the system who
 * opened each connection. The way to see the traffic is a tunnel: the system
 * gives the app a device that carries the packets of the machine, and the
 * app decides what happens to them.
 *
 * This tunnel takes the packets and drops them. It does not carry them on.
 * That is not a bug, it is the point: the probe is here to find out who sent
 * what, and a tunnel that carries traffic would need the whole data plane
 * (the states of a connection, the packets that go back, the DNS) before it
 * could say anything useful. So the probe takes the traffic, names it, and
 * lets it fail. The window says so in big letters.
 *
 * The tunnel can take everything, or only one address. Taking everything is
 * the honest way to find out how many apps can be named, but the machine has
 * no network while it is on. Taking one address is safe: the rest of the
 * machine keeps working.
 */
class CaptureTunnelService : VpnService() {

    companion object {
        const val ACTION_START = "com.sdpong.proxiroute.probe.START"
        const val ACTION_STOP = "com.sdpong.proxiroute.probe.STOP"
        const val EXTRA_TARGET = "target"
        const val EXTRA_LABEL = "label"

        const val DEFAULT_TARGET = "1.1.1.1"
        const val TARGET_ALL = "all"

        private const val NOTIFICATION_ID = 4101
        private const val CHANNEL_ID = "probe_tunnel"

        private const val TUN_ADDRESS = "10.77.0.2"
        private const val TUN_PREFIX = 32
        private const val MTU = 1500
        private const val BUFFER_SIZE = 32 * 1024
        private const val PROTOCOL_TCP = 6
        private const val PROTOCOL_UDP = 17

        /** Whether the tunnel is up. The window reads this. */
        @Volatile
        var running: Boolean = false
            private set
    }

    /** The device the system gave us. */
    private var tunnel: ParcelFileDescriptor? = null

    /** The name of the resolver for the machine's question. */
    private val resolver by lazy { UidResolver(this) }

    /** Where the tunnel thread is writing what it saw. */
    private var reader: Thread? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopTunnel()
            return START_NOT_STICKY
        }
        if (running) {
            return START_NOT_STICKY
        }

        val target = intent?.getStringExtra(EXTRA_TARGET)?.takeIf { it.isNotBlank() }
            ?: DEFAULT_TARGET
        val label = intent?.getStringExtra(EXTRA_LABEL)?.takeIf { it.isNotBlank() }
            ?: target

        if (!startInForeground(label)) {
            ProbeRepository.note("隧道没起来：系统不允许前台服务")
            stopSelf()
            return START_NOT_STICKY
        }

        running = true
        ProbeRepository.setTunnelRunning(true, label)
        ProbeRepository.note("隧道已开，抓取目标：$label")

        reader = Thread({ loop(target) }, "probe-tunnel").also { it.start() }
        return START_STICKY
    }

    override fun onDestroy() {
        stopTunnel()
        super.onDestroy()
    }

    override fun onRevoke() {
        stopTunnel()
        super.onRevoke()
    }

    /** Put the tunnel down and let the machine have its network back. */
    private fun stopTunnel() {
        running = false
        runCatching { tunnel?.close() }
        tunnel = null
        reader = null
        if (ProbeRepository.tunnelRunning.value) {
            ProbeRepository.setTunnelRunning(false, "")
            ProbeRepository.note("隧道已关")
        }
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /** The long wait at the device, reading and naming. */
    private fun loop(target: String) {
        val route = routeOf(target)
        var descriptor: ParcelFileDescriptor? = null
        try {
            val builder = Builder()
                .setSession("ProxiRoute 诊断")
                .setMtu(MTU)
                .addAddress(TUN_ADDRESS, TUN_PREFIX)
                .addRoute(route.address, route.prefix)

            descriptor = builder.establish()
            if (descriptor == null) {
                ProbeRepository.note("隧道建立失败：系统拒绝了请求")
                running = false
                ProbeRepository.setTunnelRunning(false, "")
                stopSelf()
                return
            }
            tunnel = descriptor

            // The platform asks what is under the tunnel. Without this the
            // tunnel becomes the only network of the machine and everything
            // that is not captured cannot find its way out.
            val underlying = underlyingNetworks()
            runCatching { setUnderlyingNetworks(underlying) }
                .onFailure { ProbeRepository.note("设底层网络失败：${it.message}") }

            ProbeRepository.note("隧道就绪，抓 ${route.address}/${route.prefix}")

            val stream = FileInputStream(descriptor.fileDescriptor)
            val buffer = ByteArray(BUFFER_SIZE)
            while (running) {
                val length = try {
                    stream.read(buffer)
                } catch (failure: Throwable) {
                    // The device was closed: the tunnel is down.
                    break
                }
                if (length <= 0) continue
                readPacket(buffer, length)
            }
        } catch (failure: Throwable) {
            ProbeRepository.note("隧道出错：${failure.javaClass.simpleName} ${failure.message}")
        } finally {
            runCatching { descriptor?.close() }
            tunnel = null
            if (running) {
                running = false
                ProbeRepository.setTunnelRunning(false, "")
            }
        }
    }

    /** The networks under the tunnel: everything that is not the tunnel. */
    private fun underlyingNetworks(): Array<Network> {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val all = runCatching { manager.allNetworks.toList() }.getOrElse { emptyList() }
        return all.filter { network ->
            val capabilities = runCatching { manager.getNetworkCapabilities(network) }.getOrNull()
            capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) != true
        }.toTypedArray()
    }

    /**
     * Look at one packet and, if it opens a connection, ask who sent it.
     */
    private fun readPacket(buffer: ByteArray, length: Int) {
        if (length < 20) return
        when ((buffer[0].toInt() and 0xF0) shr 4) {
            4 -> readIpv4(buffer, length)
            6 -> readIpv6(buffer, length)
        }
    }

    private fun readIpv4(buffer: ByteArray, length: Int) {
        val headerLength = (buffer[0].toInt() and 0x0F) * 4
        if (headerLength < 20 || length < headerLength) return
        val protocol = buffer[9].toInt() and 0xFF
        if (protocol != PROTOCOL_TCP && protocol != PROTOCOL_UDP) return
        if (length < headerLength + 4) return

        val source = formatIpv4(buffer, 12)
        val destination = formatIpv4(buffer, 16)
        val sourcePort = ((buffer[headerLength].toInt() and 0xFF) shl 8) or
            (buffer[headerLength + 1].toInt() and 0xFF)
        val destinationPort = ((buffer[headerLength + 2].toInt() and 0xFF) shl 8) or
            (buffer[headerLength + 3].toInt() and 0xFF)

        nameTheConnection(protocol, source, sourcePort, destination, destinationPort)
    }

    private fun readIpv6(buffer: ByteArray, length: Int) {
        if (length < 40) return
        var offset = 40
        // Walk the chain of the extension headers until the transport header.
        var guard = 0
        while (offset + 2 <= length && guard < 8) {
            val next = buffer[offset].toInt() and 0xFF
            val size = (buffer[offset + 1].toInt() and 0xFF).toInt() + 1
            when (next) {
                0, 43, 60 -> {
                    offset += size * 8
                    guard++
                    continue
                }
                44 -> {
                    offset += 8
                    guard++
                    continue
                }
            }
            break
        }
        if (offset + 4 > length) return
        val protocol = buffer[offset - 1].toInt() and 0xFF
        if (protocol != PROTOCOL_TCP && protocol != PROTOCOL_UDP) return

        val source = formatIpv6(buffer, 8)
        val destination = formatIpv6(buffer, 24)
        val sourcePort = ((buffer[offset].toInt() and 0xFF) shl 8) or
            (buffer[offset + 1].toInt() and 0xFF)
        val destinationPort = ((buffer[offset + 2].toInt() and 0xFF) shl 8) or
            (buffer[offset + 3].toInt() and 0xFF)

        nameTheConnection(protocol, source, sourcePort, destination, destinationPort)
    }

    /**
     * Ask the machine who opened this connection, once.
     */
    private fun nameTheConnection(
        protocol: Int,
        source: String,
        sourcePort: Int,
        destination: String,
        destinationPort: Int
    ) {
        if (ProbeRepository.seen(source, sourcePort, destination, destinationPort)) return

        val local = addressOf(source, sourcePort) ?: return
        val remote = addressOf(destination, destinationPort) ?: return

        val answer = resolver.resolve(protocol, local, remote)
        ProbeRepository.addFlow(
            SeenFlow(
                sourceAddress = source,
                sourcePort = sourcePort,
                destinationAddress = destination,
                destinationPort = destinationPort,
                answer = answer,
                at = System.currentTimeMillis()
            )
        )
    }

    private fun addressOf(host: String, port: Int): InetSocketAddress? = runCatching {
        InetSocketAddress(InetAddress.getByName(host), port)
    }.getOrNull()

    private fun formatIpv4(buffer: ByteArray, offset: Int): String =
        "${buffer[offset].toInt() and 0xFF}." +
            "${buffer[offset + 1].toInt() and 0xFF}." +
            "${buffer[offset + 2].toInt() and 0xFF}." +
            "${buffer[offset + 3].toInt() and 0xFF}"

    private fun formatIpv6(buffer: ByteArray, offset: Int): String {
        val parts = ArrayList<String>(8)
        for (index in 0 until 8) {
            val high = buffer[offset + index * 2].toInt() and 0xFF
            val low = buffer[offset + index * 2 + 1].toInt() and 0xFF
            parts.add(Integer.toHexString((high shl 8) or low))
        }
        return parts.joinToString(":")
    }

    /** What to grab: one address, a range, or everything. */
    private data class Route(val address: String, val prefix: Int)

    private fun routeOf(target: String): Route {
        val text = target.trim()
        if (text.isEmpty() || text.equals(TARGET_ALL, ignoreCase = true)) {
            return Route("0.0.0.0", 0)
        }
        if (text.contains('/')) {
            val parts = text.split('/')
            val prefix = parts.getOrNull(1)?.trim()?.toIntOrNull() ?: 32
            return Route(parts[0].trim(), prefix.coerceIn(0, 32))
        }
        return Route(text, 32)
    }

    /** The notification the system shows while the tunnel is up. */
    private fun startInForeground(label: String): Boolean = runCatching {
        val manager = getSystemService(NotificationManager::class.java)
        if (manager != null) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                getString(R.string.tunnel_channel_name),
                NotificationManager.IMPORTANCE_LOW
            )
            channel.description = getString(R.string.tunnel_channel_description)
            manager.createNotificationChannel(channel)
        }

        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(getString(R.string.tunnel_notification_title))
            .setContentText(getString(R.string.tunnel_notification_text, label))
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(
                PendingIntent.getActivity(
                    this,
                    0,
                    Intent(this, com.sdpong.proxiroute.MainActivity::class.java),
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
        true
    }.getOrElse { failure ->
        ProbeRepository.note("前台通知失败：${failure.javaClass.simpleName} ${failure.message}")
        false
    }
}
