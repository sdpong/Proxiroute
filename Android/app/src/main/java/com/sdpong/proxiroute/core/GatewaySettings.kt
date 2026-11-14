package com.sdpong.proxiroute.core

import com.sdpong.proxiroute.engine.EngineRule
import com.sdpong.proxiroute.engine.ProxyEndpoint
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * How the gateway is set up.
 *
 * The two cards are the two axes of the product: the card the traffic that
 * goes straight out leaves by, and the card the traffic that goes through
 * the proxy leaves by. A phone with one card leaves them the same, which is
 * the ordinary case.
 */
data class GatewayConfig(
    /** The card the traffic that goes straight out leaves by. */
    val directCard: Int? = null,
    /** The card the traffic that goes through the proxy leaves by. */
    val proxyCard: Int? = null,
    /** Where the names are asked, when the gateway has its own. */
    val nameserver: String? = null,
    /** When this is on, the rules are not read and everything goes straight out. */
    val globalDirect: Boolean = false,
    val rules: List<EngineRule> = emptyList(),
    val proxies: List<ProxyEndpoint> = emptyList(),
    val chains: Map<String, List<String>> = emptyMap()
) {
    /** The cards the two ways out leave by. */
    val choice: EgressChoice get() = EgressChoice(directCard, proxyCard)

    /** The cards this gateway uses, the ones the person has named. */
    val cards: List<Int>
        get() = listOfNotNull(directCard, proxyCard).distinct()
}

/**
 * What the gateway is doing right now.
 *
 * The window and the service are two parts of the same program, and the
 * service has no way to talk to the window directly. They both come here.
 */
object GatewaySettings {

    private val _config = MutableStateFlow(GatewayConfig())
    val config: StateFlow<GatewayConfig> = _config.asStateFlow()

    private val _running = MutableStateFlow(false)
    val running: StateFlow<Boolean> = _running.asStateFlow()

    private val _flows = MutableStateFlow<List<FlowRecord>>(emptyList())
    val flows: StateFlow<List<FlowRecord>> = _flows.asStateFlow()

    private val _notes = MutableStateFlow<List<String>>(emptyList())
    val notes: StateFlow<List<String>> = _notes.asStateFlow()

    /** Put the settings in place. */
    fun setConfig(config: GatewayConfig) {
        _config.value = config
    }

    fun setRunning(running: Boolean) {
        _running.value = running
    }

    fun setFlows(flows: List<FlowRecord>) {
        _flows.value = flows
    }

    fun note(text: String) {
        _notes.value = (_notes.value + text).takeLast(50)
        com.sdpong.proxiroute.probe.ProbeLog.i(text)
    }
}
