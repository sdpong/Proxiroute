package com.sdpong.proxiroute.packet

import java.io.ByteArrayOutputStream

/**
 * One option of a tcp header.
 */
class TcpOption(val kind: Int, val bytes: ByteArray)

/**
 * The options of a tcp header.
 *
 * The options are what the two ends of a connection agree on before the
 * conversation starts: how big a segment may be, whether missing pieces may
 * be asked for again, how fast the window may grow, and what the clock of
 * each end is.
 *
 * The answer to a handshake has to carry the same options. A client that
 * asked for the timestamp option and gets an answer without it does not
 * treat the answer as a mistake of the middlebox — it treats the whole
 * connection as suspicious and drops the segment, so the handshake never
 * finishes and the connection silently never happens.
 */
object TcpOptions {

    const val KIND_END = 0
    const val KIND_NOOP = 1
    const val KIND_MAXIMUM_SEGMENT = 2
    const val KIND_WINDOW_SCALE = 3
    const val KIND_SACK_PERMITTED = 4
    const val KIND_TIMESTAMP = 8

    /** Read the options out of a tcp header. */
    fun parse(bytes: ByteArray, offset: Int, length: Int): List<TcpOption> {
        val out = mutableListOf<TcpOption>()
        var index = offset
        // a header that claims more options than it carries is a broken one:
        // read only what is really there
        val end = minOf(offset + length, bytes.size)
        while (index < end) {
            val kind = bytes[index].toInt() and 0xFF
            if (kind == KIND_END) break
            if (kind == KIND_NOOP) {
                index++
                continue
            }
            if (index + 1 >= end) break
            val size = bytes[index + 1].toInt() and 0xFF
            if (size < 2 || index + size > end) break
            out.add(TcpOption(kind, bytes.copyOfRange(index, index + size)))
            index += size
        }
        return out
    }

    /**
     * The options to answer a handshake with.
     *
     * Everything the client asked for is answered with the same thing, except
     * the timestamp: that one carries our clock and the echo of theirs.
     */
    fun answer(
        clientOptions: List<TcpOption>,
        timestamp: Long,
        echoedTimestamp: Long
    ): ByteArray {
        val out = ByteArrayOutputStream()
        for (option in clientOptions) {
            if (option.kind == KIND_TIMESTAMP) {
                val bytes = ByteArray(10)
                bytes[0] = KIND_TIMESTAMP.toByte()
                bytes[1] = 10
                writeInt(bytes, 2, timestamp)
                writeInt(bytes, 6, echoedTimestamp)
                out.write(bytes)
            } else {
                out.write(option.bytes)
            }
        }
        return out.toByteArray()
    }

    /** The clock of one end, as the timestamp option carries it. */
    fun timestampOf(options: List<TcpOption>): Long? {
        val option = options.firstOrNull { it.kind == KIND_TIMESTAMP } ?: return null
        if (option.bytes.size < 10) return null
        return readInt(option.bytes, 2)
    }

    /** The clock of the machine, as the timestamp option carries it. */
    fun now(): Long = System.currentTimeMillis() and 0xFFFFFFFFL

    private fun writeInt(bytes: ByteArray, offset: Int, value: Long) {
        for (index in 0 until 4) {
            bytes[offset + index] = ((value shr (24 - index * 8)) and 0xFF).toByte()
        }
    }

    private fun readInt(bytes: ByteArray, offset: Int): Long {
        var value = 0L
        for (index in 0 until 4) {
            value = (value shl 8) or (bytes[offset + index].toLong() and 0xFF)
        }
        return value
    }
}
