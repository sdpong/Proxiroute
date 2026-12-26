package com.sdpong.proxiroute.core

import com.sdpong.proxiroute.packet.IpPacket
import com.sdpong.proxiroute.packet.PacketBuilder
import com.sdpong.proxiroute.packet.TcpOption
import com.sdpong.proxiroute.packet.TcpOptions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import java.io.IOException
import java.net.InetAddress
import java.net.Socket
import java.security.SecureRandom

/**
 * One tcp conversation, from the client to the place it wants to reach.
 *
 * The tunnel takes the connection away from the client and gives it back
 * after it has been carried out somewhere else. That means the client talks
 * to a tcp endpoint that lives in this process: the answer has to come from
 * the address the client asked for, and the numbers have to line up with
 * what the client has already said.
 *
 * So there are two conversations here, not one:
 *
 *   - the one with the client, which is handled here: the handshake, the
 *     numbers, the acknowledgements, the close;
 *   - the one with the destination, which is a real socket of the machine
 *     and is handled by the kernel.
 *
 * The bytes are carried from one to the other. The numbers are not: each
 * side counts on its own.
 */
class TcpFlow(
    private val writer: TunnelWriter,
    /** The address the client is seen at, the one of the tunnel. */
    private val clientAddress: InetAddress,
    private val clientPort: Int,
    private val remoteAddress: InetAddress,
    private val remotePort: Int,
    private val exit: Exit,
    private val choice: EgressChoice,
    private val opener: FlowOpener,
    private val scope: CoroutineScope,
    private val onNote: (String) -> Unit = {}
) {

    private enum class State { NEW, CONNECTING, OPEN, CLOSING, CLOSED }

    @Volatile
    private var state = State.NEW

    /** The number of the first byte we send to the client. */
    private var ourSequence = 0L

    /** The number of the first byte we expect from the client. */
    private var theirSequence = 0L

    /**
     * The options the client asked for in its handshake.
     *
     * They have to be answered with the same options: a client that asked
     * for the timestamp option and gets an answer without it does not take
     * the answer for a mistake of the middlebox — it takes the whole
     * connection for suspicious and drops the segment, so the handshake
     * never finishes and the connection silently never happens.
     */
    private var clientOptions: List<TcpOption> = emptyList()

    /** The clock of the client, as its handshake carried it. */
    private var clientTimestamp: Long? = null

    private var socket: Socket? = null

    /** The bytes of the client, on their way to the destination. */
    private val toServer = Channel<ByteArray>(Channel.UNLIMITED)

    /** When the flow was last heard from. */
    private val lastSeen = java.util.concurrent.atomic.AtomicLong(System.currentTimeMillis())

    /** Whether the client said the conversation is over. */
    private var clientFinished = false

    /** Whether the destination said it is done. */
    private var serverFinished = false

    /** How many bytes went each way. */
    @Volatile
    var bytesToClient: Long = 0L
        private set

    @Volatile
    var bytesToServer: Long = 0L
        private set

    /** Whether the flow is done. */
    val closed: Boolean get() = state == State.CLOSED

    /**
     * A packet from the client arrived.
     */
    fun onPacket(packet: IpPacket) {
        if (state == State.CLOSED) return
        lastSeen.set(System.currentTimeMillis())
        val flags = packet.flags

        // the client says the conversation is over
        if (flags and PacketBuilder.FLAG_RST != 0) {
            close()
            return
        }

        // the beginning of the conversation
        if (flags and PacketBuilder.FLAG_SYN != 0) {
            if (state == State.NEW) {
                theirSequence = packet.sequence + 1
                ourSequence = randomNumber()
                clientOptions = packet.tcpOptions
                clientTimestamp = TcpOptions.timestampOf(clientOptions)
                state = State.CONNECTING
                connect()
            }
            return
        }

        // the client is talking: data, a close, or only an acknowledgement
        val payload = packet.payload
        val finished = flags and PacketBuilder.FLAG_FIN != 0
        val consumed = payload.size + if (finished) 1 else 0
        if (consumed == 0) return

        theirSequence = packet.sequence + consumed

        if (payload.isNotEmpty()) {
            bytesToServer += payload.size
            toServer.trySend(payload)
        }
        if (finished) {
            // the end of the stream, on the way out
            clientFinished = true
            toServer.trySend(ByteArray(0))
        }
        acknowledge()
    }

    /**
     * Open the socket and answer the client.
     *
     * The answer is sent after the socket is open, not before: when the
     * destination cannot be reached, the client is told so at once instead
     * of waiting for a connection that is never going to happen.
     */
    private fun connect() {
        scope.launch {
            try {
                val opened = opener.open(exit, remoteAddress, remotePort, choice)
                if (state == State.CLOSED) {
                    // the flow was let go while its socket was being opened
                    runCatching { opened.close() }
                    return@launch
                }
                socket = opened
                state = State.OPEN
                // the answer to the handshake of the client
                sendToClient(PacketBuilder.FLAG_SYN or PacketBuilder.FLAG_ACK, ByteArray(0))
                onNote("握手答了：${remoteAddress.hostAddress}:$remotePort")
                launch { pumpFromServer(opened) }
                launch { pumpToServer(opened) }
            } catch (failure: Throwable) {
                onNote(
                    "出不去：${remoteAddress.hostAddress}:$remotePort " +
                        "(${(failure.message ?: failure.javaClass.simpleName)})"
                )
                sendReset()
                close()
            }
        }
    }

    /** The bytes that come from the destination, on their way to the client. */
    private suspend fun pumpFromServer(opened: Socket) {
        try {
            // 取流的动作也在 try 里面：socket 已经关掉的时候，
            // getInputStream() 自己就会抛错，而那条错如果没人接，
            // 整个 App 就没了 —— 一条流的死法不该带走别的流。
            val input = opened.getInputStream()
            val buffer = ByteArray(BUFFER_SIZE)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (count == 0) continue
                bytesToClient += count
                lastSeen.set(System.currentTimeMillis())
                sendToClient(PacketBuilder.FLAG_ACK, buffer.copyOf(count))
            }
        } catch (failure: IOException) {
            // the socket died; the client is told below
        } catch (failure: Throwable) {
            // 别的一种死法：一条流怎么死的都有，没有一种值得让机器上
            // 别的流陪葬
        }
        if (state != State.CLOSED) {
            state = State.CLOSING
            serverFinished = true
            // the other end closed: the client is told so
            runCatching { sendToClient(PacketBuilder.FLAG_FIN or PacketBuilder.FLAG_ACK, ByteArray(0)) }
        }
        if (clientFinished && serverFinished) close()
    }

    /** The bytes that come from the client, on their way to the destination. */
    private suspend fun pumpToServer(opened: Socket) {
        try {
            // 同上：取流的动作也在 try 里面
            val output = opened.getOutputStream()
            for (payload in toServer) {
                if (payload.isEmpty()) {
                    opened.shutdownOutput()
                } else {
                    output.write(payload)
                    output.flush()
                }
            }
        } catch (failure: IOException) {
            // the socket died
        } catch (failure: Throwable) {
            // 别的一种死法
        }
    }

    /** Tell the client that its bytes arrived. */
    private fun acknowledge() {
        sendToClient(PacketBuilder.FLAG_ACK, ByteArray(0))
    }

    /**
     * Put one packet into the tunnel, on its way to the client.
     *
     * The source of the packet is the address the client asked for: the
     * client believes it is talking to that address, and a packet from
     * anywhere else would be dropped.
     */
    private fun sendToClient(flags: Int, payload: ByteArray) {
        if (state == State.CLOSED) return
        val sequence = ourSequence
        val packet = PacketBuilder.tcp(
            source = remoteAddress,
            destination = clientAddress,
            sourcePort = remotePort,
            destinationPort = clientPort,
            sequence = sequence,
            acknowledgment = theirSequence,
            flags = flags,
            options = optionsForClient(),
            payload = payload
        )
        // a handshake and a close each take one number of their own
        ourSequence += if (flags and (PacketBuilder.FLAG_SYN or PacketBuilder.FLAG_FIN) != 0) {
            1
        } else {
            payload.size
        }
        writer.write(packet)
    }

    /**
     * Tell the client that the door is closed.
     *
     * The answer to a handshake that carries no acknowledgement is a reset
     * with the number zero and the number of the segment it answers in the
     * acknowledgement field.
     */
    private fun sendReset() {
        val packet = PacketBuilder.tcp(
            source = remoteAddress,
            destination = clientAddress,
            sourcePort = remotePort,
            destinationPort = clientPort,
            sequence = 0L,
            acknowledgment = theirSequence,
            flags = PacketBuilder.FLAG_RST or PacketBuilder.FLAG_ACK,
            options = optionsForClient(),
            payload = ByteArray(0)
        )
        writer.write(packet)
    }

    /**
     * The options to answer the client with.
     *
     * Everything the client asked for is answered with the same thing,
     * except the timestamp: that one carries our clock and the echo of
     * theirs. Once the clock is in play every segment has to carry it, or
     * the client takes the missing clock for an attack and drops the
     * segment.
     */
    private fun optionsForClient(): ByteArray {
        if (clientOptions.isEmpty()) return ByteArray(0)
        return TcpOptions.answer(clientOptions, TcpOptions.now(), clientTimestamp ?: 0L)
    }

    /** Whether the flow has been quiet for too long. */
    fun idleFor(milliseconds: Long): Boolean =
        System.currentTimeMillis() - lastSeen.get() > milliseconds

    /** The conversation is over. */
    fun close() {
        if (state == State.CLOSED) return
        state = State.CLOSED
        toServer.close()
        runCatching { socket?.close() }
    }

    /** A number to start the conversation with. */
    private fun randomNumber(): Long {
        val number = SecureRandom().nextInt().toLong() and 0xFFFFFFFFL
        return if (number == 0L) 1L else number
    }

    private companion object {
        const val BUFFER_SIZE = 16 * 1024
    }
}
