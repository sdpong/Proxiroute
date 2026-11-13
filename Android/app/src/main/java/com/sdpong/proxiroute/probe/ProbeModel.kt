package com.sdpong.proxiroute.probe

import android.net.Network

/**
 * What the probe found out about one network of the machine.
 *
 * The names are the ones the platform uses, so that a person who reads the
 * log of the system can find the same thing there.
 */
data class NetworkRow(
    /** The name of this network, in a form that is the same on every version. */
    val id: Long,
    val network: Network,
    val transports: List<String>,
    val interfaceName: String?,
    val addresses: List<String>,
    val isValidated: Boolean,
    val isMetered: Boolean,
    val isCellular: Boolean,
    /** The card this network belongs to, when the probe could tell. */
    val subscriptionId: Int?,
    val cardName: String?,
    val mappingSource: String
)

/** One card in the machine. */
data class SimRow(
    val subscriptionId: Int,
    val slotIndex: Int,
    val carrierName: String?,
    val displayName: String?,
    val countryIso: String?,
    val mcc: Int?,
    val mnc: Int?,
    val dataNetwork: Network?,
    /** The networks the person put on this card by hand. */
    val linkedNetworkIds: List<Long>,
    val mappingSource: String
)

/** The answer of the machine to the question "who opened this connection". */
sealed class OwnerAnswer {
    /** The machine said, and this is who it is. */
    data class Known(val uid: Int, val packages: List<String>) : OwnerAnswer()

    /** The machine was asked and it did not know: the connection is not there. */
    object Unknown : OwnerAnswer()

    /** The machine was asked and it refused: we are not the active tunnel. */
    object Refused : OwnerAnswer()

    /** The question could not be asked at all: the method is not there. */
    data class Unsupported(val reason: String) : OwnerAnswer()
}

/** One connection that the diagnostic tunnel saw. */
data class SeenFlow(
    val sourceAddress: String,
    val sourcePort: Int,
    val destinationAddress: String,
    val destinationPort: Int,
    val answer: OwnerAnswer,
    val at: Long
)

/** The answer of the machine to the question "where did this go out". */
data class EgressAnswer(
    val boundTo: String,
    val egressAddress: String?,
    val localAddress: String?,
    val milliseconds: Long,
    val ok: Boolean,
    val message: String
)
