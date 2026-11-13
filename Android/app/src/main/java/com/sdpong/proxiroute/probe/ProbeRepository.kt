package com.sdpong.proxiroute.probe

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * What the probe knows, in one place.
 *
 * The window and the tunnel are two parts of the same program, and the tunnel
 * has no way to talk to the window directly. They both come here instead.
 */
object ProbeRepository {

    private val _networks = MutableStateFlow<List<NetworkRow>>(emptyList())
    val networks: StateFlow<List<NetworkRow>> = _networks.asStateFlow()

    private val _sims = MutableStateFlow<List<SimRow>>(emptyList())
    val sims: StateFlow<List<SimRow>> = _sims.asStateFlow()

    private val _flows = MutableStateFlow<List<SeenFlow>>(emptyList())
    val flows: StateFlow<List<SeenFlow>> = _flows.asStateFlow()

    private val _tunnelRunning = MutableStateFlow(false)
    val tunnelRunning: StateFlow<Boolean> = _tunnelRunning.asStateFlow()

    private val _tunnelTarget = MutableStateFlow<String>("")
    val tunnelTarget: StateFlow<String> = _tunnelTarget.asStateFlow()

    private val _egress = MutableStateFlow<EgressAnswer?>(null)
    val egress: StateFlow<EgressAnswer?> = _egress.asStateFlow()

    private val _notes = MutableStateFlow<List<String>>(emptyList())
    val notes: StateFlow<List<String>> = _notes.asStateFlow()

    /** The cards the person put on the networks by hand: network id to card. */
    private val _manualCards = MutableStateFlow<Map<Long, Int>>(emptyMap())
    val manualCards: StateFlow<Map<Long, Int>> = _manualCards.asStateFlow()

    fun setNetworks(rows: List<NetworkRow>) {
        _networks.value = rows
    }

    fun setSims(rows: List<SimRow>) {
        _sims.value = rows
    }

    fun setTunnelRunning(running: Boolean, target: String = "") {
        _tunnelRunning.value = running
        _tunnelTarget.value = target
    }

    fun setEgress(answer: EgressAnswer?) {
        _egress.value = answer
    }

    fun note(text: String) {
        _notes.value = (_notes.value + text).takeLast(50)
        ProbeLog.i(text)
    }

    /** Put a card on a network, or take it off again. */
    fun setManualCard(networkId: Long, subscriptionId: Int?) {
        val current = _manualCards.value.toMutableMap()
        if (subscriptionId == null) {
            current.remove(networkId)
        } else {
            current[networkId] = subscriptionId
        }
        _manualCards.value = current
    }

    /** Put the cards on the networks, all at once. */
    fun setManualCards(cards: Map<Long, Int>) {
        _manualCards.value = cards
    }

    /** One flow was seen by the tunnel. */
    fun addFlow(flow: SeenFlow) {
        val current = _flows.value
        // The same connection is seen more than once: the client sends its
        // first packet again when the answer does not come. It is one
        // connection, so it is counted once.
        val exists = current.any {
            it.sourceAddress == flow.sourceAddress &&
                it.sourcePort == flow.sourcePort &&
                it.destinationAddress == flow.destinationAddress &&
                it.destinationPort == flow.destinationPort
        }
        if (!exists) {
            _flows.value = (listOf(flow) + current).take(200)
        }
    }

    fun clearFlows() {
        _flows.value = emptyList()
    }

    /** Whether the tunnel already saw this connection. */
    fun seen(
        sourceAddress: String,
        sourcePort: Int,
        destinationAddress: String,
        destinationPort: Int
    ): Boolean = _flows.value.any {
        it.sourceAddress == sourceAddress &&
            it.sourcePort == sourcePort &&
            it.destinationAddress == destinationAddress &&
            it.destinationPort == destinationPort
    }

    /** How many of the flows the machine could name. */
    fun hitRate(): Pair<Int, Int> {
        val current = _flows.value
        val known = current.count { it.answer is OwnerAnswer.Known }
        return known to current.size
    }
}
