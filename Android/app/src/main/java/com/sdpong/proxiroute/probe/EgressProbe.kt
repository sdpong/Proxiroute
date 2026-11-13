package com.sdpong.proxiroute.probe

import android.net.Network
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.regex.Pattern

/**
 * Where the traffic of one socket went out.
 *
 * The question the probe asks is the one the whole two-card design rests on:
 * can a socket be told to leave by one card while another card is the one
 * that the rest of the machine uses? The platform says yes: Network has a
 * bindSocket() that ties an unconnected socket to one network, and the
 * official documentation of setUnderlyingNetworks() says that this is the
 * case that method exists for.
 *
 * Two things show that it worked:
 *
 *   - the address the kernel gave the socket for the trip. Two cards have
 *     two different local addresses, and the socket gets the one of the card
 *     it was bound to. This needs nothing from the outside world.
 *   - the address the outside world saw. A place on the internet that says
 *     back which address the request came from. This is the proof that the
 *     traffic really left by that card and not by another one.
 *
 * The second one needs the network of the machine to reach the outside
 * world, so it can fail while the first one already proved the point. Both
 * are reported, and the report says which one is which.
 */
class EgressProbe {

    /** A place that says back which address the request came from. */
    private data class Echo(val host: String, val path: String)

    /**
     * The places to ask, in order.
     *
     * They are plain http on purpose: the answer is a line of text and the
     * probe has no business doing cryptography before it has proved that it
     * can choose a card.
     */
    private val echoes = listOf(
        Echo("api.ipify.org", "/"),
        Echo("ifconfig.me", "/ip"),
        Echo("icanhazip.com", "/"),
        Echo("myip.ipip.net", "/")
    )

    private val addressPattern: Pattern = Pattern.compile("(\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3})")

    /**
     * Open one socket on one network and see where it comes out.
     *
     * The label is what the person in front of the screen will read, so it
     * says which card was used.
     */
    fun probe(network: Network, label: String): EgressAnswer {
        val started = System.currentTimeMillis()
        var socket: Socket? = null
        try {
            socket = Socket()
            // The socket must not be connected yet: the binding says which
            // card the traffic goes out on, and it can only be said before
            // the trip starts.
            network.bindSocket(socket)

            val (echo, address) = firstReachable(echoes, network)
                ?: return EgressAnswer(
                    boundTo = label,
                    egressAddress = null,
                    localAddress = null,
                    milliseconds = System.currentTimeMillis() - started,
                    ok = false,
                    message = "绑卡成功，但出口地址问不到：这张卡上连不上回显服务"
                )

            socket.connect(InetSocketAddress(address, PORT), CONNECT_TIMEOUT_MS)
            val local = socket.localAddress?.hostAddress

            val body = readBody(socket, echo)
            val public = body?.let { findAddress(it) }

            val message = when {
                public != null -> "出口地址来自 $echo.host（外部看到）"
                local != null -> "外部没回答出口地址，但内核给的本地地址是 $local"
                else -> "连上了，但两样地址都没拿到"
            }
            val answer = EgressAnswer(
                boundTo = label,
                egressAddress = public,
                localAddress = local,
                milliseconds = System.currentTimeMillis() - started,
                ok = local != null,
                message = message
            )
            ProbeLog.i("出口 $label：外部=${public ?: "无"} 本地=${local ?: "无"} ${answer.milliseconds}ms")
            return answer
        } catch (failure: Throwable) {
            val answer = EgressAnswer(
                boundTo = label,
                egressAddress = null,
                localAddress = null,
                milliseconds = System.currentTimeMillis() - started,
                ok = false,
                message = failure.javaClass.simpleName + ": " + (failure.message ?: "")
            )
            ProbeLog.i("出口 $label：失败 ${answer.message}")
            return answer
        } finally {
            runCatching { socket?.close() }
        }
    }

    /** The first place that answers on this network, and its address. */
    private fun firstReachable(candidates: List<Echo>, network: Network): Pair<Echo, InetAddress>? {
        for (candidate in candidates) {
            val addresses = runCatching { network.getAllByName(candidate.host) }.getOrNull()
                ?: continue
            val address = addresses.firstOrNull { it is Inet4Address } ?: addresses.firstOrNull()
            if (address != null) return candidate to address
        }
        return null
    }

    /** Ask the place and read what it says. */
    private fun readBody(socket: Socket, echo: Echo): String? = runCatching {
        val request = "GET ${echo.path} HTTP/1.0\r\n" +
            "Host: ${echo.host}\r\n" +
            "User-Agent: ProxiRouteProbe\r\n" +
            "Accept: */*\r\n" +
            "Connection: close\r\n\r\n"
        socket.getOutputStream().apply {
            write(request.toByteArray())
            flush()
        }
        val reader = BufferedReader(InputStreamReader(socket.getInputStream()))
        val text = StringBuilder()
        var line = reader.readLine()
        while (line != null && text.length < MAX_BODY) {
            text.append(line).append('\n')
            line = reader.readLine()
        }
        text.toString()
    }.getOrNull()

    /** The first address that looks like an address. */
    private fun findAddress(text: String): String? {
        val matcher = addressPattern.matcher(text)
        if (matcher.find()) {
            val candidate = matcher.group(1) ?: return null
            // The header of the answer also carries numbers; an address in it
            // is still an address, but a nonsense one is not worth reporting.
            if (candidate.split('.').all { part -> part.toIntOrNull() in 0..255 }) {
                return candidate
            }
        }
        return null
    }

    private companion object {
        const val PORT = 80
        const val CONNECT_TIMEOUT_MS = 8_000
        const val MAX_BODY = 8 * 1024
    }
}
