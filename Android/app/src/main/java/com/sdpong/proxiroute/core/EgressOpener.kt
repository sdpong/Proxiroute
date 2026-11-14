package com.sdpong.proxiroute.core

import android.net.Network
import kotlinx.coroutines.delay
import java.io.DataInputStream
import java.io.IOException
import java.io.OutputStream
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketException

/**
 * Where the networks of the machine can be found.
 *
 * The network is asked for again every time a socket is opened. A network
 * that was found an hour ago may be gone, and the number that names it may
 * now belong to another network: the number that names a network changes
 * when the network of the machine is rebuilt, the one that does not change
 * is the handle.
 */
interface EgressNetworkSource {

    /**
     * The network of this card, as the machine has it right now.
     *
     * A card of null means the network the machine uses on its own: the
     * traffic of the tunnel has to leave by some network, and the one under
     * the tunnel is the one that was there before the tunnel was opened.
     */
    fun network(card: Int?): Network?

    /** The name of a network, for the log. */
    fun describe(network: Network): String
}

/**
 * How a flow gets a socket to go out on.
 *
 * The data plane only has to know this much: the real thing lives in the
 * gateway, and a test on the machine can put something else in its place.
 */
interface FlowOpener {

    /** The socket of a stream. */
    suspend fun open(
        exit: Exit,
        remote: InetAddress,
        remotePort: Int,
        choice: EgressChoice
    ): Socket

    /** The socket of a datagram, and the address it is bound to. */
    suspend fun openDatagram(
        choice: EgressChoice,
        host: String,
        port: Int
    ): Pair<DatagramSocket, InetAddress>
}

/**
 * The socket a flow goes out on.
 *
 * Two things make this harder than opening a socket:
 *
 *   - The traffic of the machine goes into the tunnel, so a socket that is
 *     not told otherwise would go into the tunnel and come back in. The
 *     socket is either bound to the network it is meant to leave by, or
 *     taken out of the tunnel by the tunnel itself.
 *   - Binding a socket to a network is refused for a while after the tunnel
 *     has been rebuilt. The refusal is not wrong, it is the machine tidying
 *     up, and the right answer is to wait and try again.
 */
class EgressOpener(
    private val source: EgressNetworkSource,
    /** Take a socket out of the tunnel, when there is no network to bind it to. */
    private val protect: (Socket) -> Boolean,
    /** The same for a socket of datagrams. */
    private val protectDatagram: (DatagramSocket) -> Boolean = { false },
    private val onNote: (String) -> Unit = {}
) : FlowOpener {

    /**
     * Open the socket the flow goes out on.
     *
     * The network is the one the choice names; when the choice names none,
     * the socket is taken out of the tunnel and goes out by the network the
     * machine uses on its own.
     */
    override suspend fun open(
        exit: Exit,
        remote: InetAddress,
        remotePort: Int,
        choice: EgressChoice
    ): Socket {
        if (exit is Exit.Blocked) {
            throw IOException("这条流被规则挡住了")
        }
        val card = choice.cardFor(exit)
        val socket = Socket()
        try {
            onNote("出口：${exit.label}，走卡 ${card?.toString() ?: "机器自己用的那张"}")
            val network = bind(card) { target -> target.bindSocket(socket) }
            if (network == null) protect(socket)
            when (exit) {
                is Exit.Direct -> {
                    onNote("出口要连 ${remote.hostAddress}:$remotePort")
                    socket.connect(InetSocketAddress(remote, remotePort), CONNECT_TIMEOUT_MS)
                    onNote("出口连上了 ${remote.hostAddress}:$remotePort 本地=${socket.localAddress?.hostAddress}")
                }
                is Exit.Proxy -> {
                    val address = resolve(exit.host, network)
                    socket.connect(InetSocketAddress(address, exit.port), CONNECT_TIMEOUT_MS)
                    handshake(socket, exit, remote, remotePort)
                }
                is Exit.Blocked -> throw IOException("这条流被规则挡住了")
            }
            return socket
        } catch (failure: Throwable) {
            runCatching { socket.close() }
            throw failure
        }
    }

    /**
     * Open a socket for datagrams.
     *
     * A datagram cannot go through a proxy that only carries streams, so the
     * way out of a udp flow is always the direct one.
     */
    override suspend fun openDatagram(
        choice: EgressChoice,
        host: String,
        port: Int
    ): Pair<DatagramSocket, InetAddress> {
        val socket = DatagramSocket()
        try {
            val card = choice.directCard
            val network = bind(card) { target -> target.bindSocket(socket) }
            if (network == null) protectDatagram(socket)
            val address = resolve(host, network)
            socket.connect(InetSocketAddress(address, port))
            return socket to address
        } catch (failure: Throwable) {
            runCatching { socket.close() }
            throw failure
        }
    }

    /**
     * Tie the socket to the card it is meant to leave by.
     *
     * The machine refuses this for a short while after the tunnel has been
     * rebuilt. The wait is not a fixed number of seconds: the window has
     * been seen between ten seconds and a minute, and it ends on its own.
     */
    private suspend fun bind(card: Int?, attach: (Network) -> Unit): Network? {
        var attempt = 0
        var waited = 0L
        while (attempt < MAX_ATTEMPTS) {
            val network = source.network(card)
            if (network == null) {
                if (card == null) {
                    // 机器下面没有网络了：出站 socket 只能靠 protect
                    // 排除出隧道，这是最后一道办法
                    onNote("机器下面没有网络了，出站 socket 靠 protect 排除隧道")
                    return null
                }
                onNote("出口卡 $card 的网还没起来，等它")
                delay(WAIT_MS)
                waited += WAIT_MS
                attempt++
                continue
            }
            try {
                attach(network)
                onNote("出口绑好了：卡 ${card?.toString() ?: "默认"}（${source.describe(network)}）")
                return network
            } catch (failure: SocketException) {
                if (!isRefused(failure)) throw failure
                attempt++
                waited += WAIT_MS
                // The reason is written down: which card was refused and what
                // the machine said. Without it there is no way to tell a
                // machine that is tidying up from a machine that will never
                // let this app out.
                onNote(
                    "绑卡被机器拒绝了（第 $attempt 次，卡 ${card?.toString() ?: "默认"}，" +
                        "${source.describe(network)}）：${failure.message ?: failure.javaClass.simpleName}"
                )
                delay(WAIT_MS)
            }
        }
        throw IOException("等了 ${waited / 1000} 秒也绑不上出口卡 ${card?.toString() ?: "默认"}")
    }

    /** Whether the machine is only asking for time. */
    private fun isRefused(failure: SocketException): Boolean {
        val text = failure.message ?: ""
        return text.contains("EPERM") || text.contains("Permission denied")
    }

    /** The address of a name, looked up on the network the socket leaves by. */
    private fun resolve(host: String, network: Network?): InetAddress {
        if (network != null) {
            val addresses = runCatching { network.getAllByName(host) }.getOrNull()
            if (!addresses.isNullOrEmpty()) return addresses[0]
        }
        return InetAddress.getByName(host)
    }

    /** The handshake the proxy server wants before the traffic starts. */
    private fun handshake(
        socket: Socket,
        exit: Exit.Proxy,
        remote: InetAddress,
        remotePort: Int
    ) {
        when (exit.type.lowercase()) {
            "socks5" -> socks5(socket, remote, remotePort)
            "http" -> httpConnect(socket, exit, remote, remotePort)
            else -> throw IOException("不认识的代理类型：${exit.type}")
        }
    }

    /** The handshake of a socks5 server. */
    private fun socks5(socket: Socket, remote: InetAddress, remotePort: Int) {
        val output = socket.getOutputStream()
        val input = DataInputStream(socket.getInputStream())

        // the greeting: one way of saying who we are, no name
        output.write(byteArrayOf(0x05, 0x01, 0x00))
        output.flush()
        val answer = input.readUnsignedByte()
        if (answer != 0x05) throw IOException("socks5 服务器没有回答握手")

        // the request: connect to this address
        val request = java.io.ByteArrayOutputStream()
        request.write(byteArrayOf(0x05, 0x01, 0x00))
        val bytes = remote.address
        if (bytes.size == 4) {
            request.write(0x01)
            request.write(bytes)
        } else {
            request.write(0x04)
            request.write(bytes)
        }
        request.write((remotePort shr 8).and(0xFF))
        request.write(remotePort and 0xFF)
        output.write(request.toByteArray())
        output.flush()

        val reply = input.readUnsignedByte()
        val status = input.readUnsignedByte()
        if (reply != 0x05 || status != 0x00) {
            throw IOException("socks5 服务器拒绝了连接（$status）")
        }
        // the address the server says it is bound to, which is of no use here
        when (input.readUnsignedByte()) {
            0x01 -> readExactly(input, 4)
            0x04 -> readExactly(input, 16)
            0x03 -> readExactly(input, input.readUnsignedByte().toInt())
            else -> readExactly(input, 4)
        }
        input.readUnsignedShort()
    }

    /** The handshake of an http proxy: a tunnel to the place the client wants. */
    private fun httpConnect(
        socket: Socket,
        exit: Exit.Proxy,
        remote: InetAddress,
        remotePort: Int
    ) {
        val output: OutputStream = socket.getOutputStream()
        val request = buildString {
            append("CONNECT ")
            append(remote.hostAddress)
            append(':')
            append(remotePort)
            append(" HTTP/1.1\r\nHost: ")
            append(remote.hostAddress)
            append(':')
            append(remotePort)
            append("\r\n")
            if (!exit.username.isNullOrEmpty()) {
                val pair = "${exit.username}:${exit.password ?: ""}"
                val encoded = java.util.Base64.getEncoder().encodeToString(pair.toByteArray())
                append("Proxy-Authorization: Basic ").append(encoded).append("\r\n")
            }
            append("\r\n")
        }
        output.write(request.toByteArray())
        output.flush()

        val input = DataInputStream(socket.getInputStream())
        val line = StringBuilder()
        while (true) {
            val byte = input.read()
            if (byte < 0) throw IOException("http 代理没有回答 CONNECT")
            if (byte == '\n'.code) break
            if (byte != '\r'.code) line.append(byte.toChar())
        }
        val status = line.toString().split(' ').getOrNull(1)?.toIntOrNull()
        if (status == null || status !in 200..299) {
            throw IOException("http 代理拒绝了 CONNECT（$status）")
        }
        // the rest of the answer is of no use here
        while (true) {
            val byte = input.read()
            if (byte < 0) break
            if (byte == '\n'.code) break
        }
    }

    private companion object {
        const val CONNECT_TIMEOUT_MS = 10_000
        const val WAIT_MS = 5_000L
        const val MAX_ATTEMPTS = 24
    }
}

/** Read exactly this many bytes, or say that there are not enough. */
private fun readExactly(input: DataInputStream, count: Int) {
    val buffer = ByteArray(count)
    input.readFully(buffer)
}
