package com.sdpong.proxiroute.core

import java.io.IOException
import java.io.OutputStream

/**
 * The way back into the tunnel.
 *
 * The tunnel is one device with two ends. The packets that come out of it
 * are the ones the machine sends; the packets that go into it are the ones
 * the machine receives. This is the door into the second kind.
 */
class TunnelWriter(private val output: OutputStream) {

    /** Whether the tunnel is still there. */
    @Volatile
    var open: Boolean = true
        private set

    /**
     * Put one packet into the tunnel.
     *
     * Several threads write here, so the writes are one at a time. A packet
     * that cannot be written is the end of the tunnel, not an error worth
     * shouting about: the flow that wanted it is already gone.
     */
    @Synchronized
    fun write(packet: ByteArray) {
        if (!open) return
        try {
            output.write(packet)
        } catch (failure: IOException) {
            open = false
            com.sdpong.proxiroute.probe.ProbeLog.e(
                "隧道写不进去了：${failure.javaClass.simpleName} ${failure.message}"
            )
        }
    }

    /** Close the door. */
    @Synchronized
    fun close() {
        open = false
        runCatching { output.close() }
    }
}
