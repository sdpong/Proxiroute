package com.sdpong.proxiroute.probe

import android.net.Network
import android.os.Build

/**
 * The name of one network, in a form that is the same on every version.
 *
 * The platform had two ways to say which network this is. The old one,
 * getNetworkId(), was taken out of the public parts in Android 14. The new
 * one, getNetworkHandle(), is there from Android 12 and is what the
 * platform itself uses to tell networks apart.
 *
 * The probe uses the new one when the machine has it, and asks the old one
 * by name when it does not. The number is only ever used as a name: to say
 * which network a row is about, and to remember what the person put on it.
 */
object NetworkId {

    fun of(network: Network): Long {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return runCatching { network.networkHandle }.getOrElse { -1L }
        }
        val legacy = runCatching {
            Network::class.java.getMethod("getNetworkId").invoke(network) as Int
        }.getOrNull()
        return legacy?.toLong() ?: -1L
    }
}
