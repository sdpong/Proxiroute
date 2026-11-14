package com.sdpong.proxiroute.core

/**
 * How a flow leaves the machine.
 *
 * The rule engine decides this; the data plane only has to carry it out. The
 * two are kept apart on purpose: the engine is about the traffic, the data
 * plane is about the sockets, and the same engine has to be readable by the
 * window without dragging the sockets along.
 */
sealed class Exit {

    /** Straight out, to the place the client asked for. */
    object Direct : Exit()

    /** Not at all. */
    object Blocked : Exit()

    /**
     * Through a proxy server.
     *
     * The name is the one the proxy server is asked for. The address is not
     * remembered on purpose: a name that has gone stale would take the
     * traffic to a place the client did not ask for.
     */
    data class Proxy(
        val host: String,
        val port: Int,
        val type: String,
        val username: String? = null,
        val password: String? = null
    ) : Exit()

    /** The name of the way out, as the window shows it. */
    val label: String
        get() = when (this) {
            is Direct -> "直连"
            is Blocked -> "拦截"
            is Proxy -> "$type $host:$port"
        }
}

/**
 * Which card each way out goes by.
 *
 * The two are separate on purpose: the card that carries the traffic of the
 * machine is not the card that carries the traffic of the proxy. A phone
 * with two cards can send its own traffic by one and the traffic of the
 * proxy by the other, and that is the whole point of the second axis of the
 * product.
 *
 * A card is named by its subscription, not by the network it happens to be
 * carrying: the network comes and goes, the card does not.
 */
data class EgressChoice(
    /** The card the traffic that goes straight out leaves by. */
    val directCard: Int? = null,
    /** The card the traffic that goes through the proxy leaves by. */
    val proxyCard: Int? = null
) {
    fun cardFor(exit: Exit): Int? = when (exit) {
        is Exit.Proxy -> proxyCard
        else -> directCard
    }

    /**
     * This choice with the card of one flow put first.
     *
     * A program that has been given a card leaves by that card, whichever
     * way out it takes: a flow that goes through a proxy still has to reach
     * the proxy by the card its program was given, or the two halves of the
     * product would leave by two different cards without anyone asking.
     *
     * Null means nobody has given this flow a card of its own, and the
     * choice stays as it was.
     */
    fun forCard(card: Int?): EgressChoice =
        if (card == null) this else copy(directCard = card, proxyCard = card)
}

/**
 * What a flow does, and which card it leaves by.
 *
 * The rules say what a flow does; the program behind it may say which card
 * it leaves by. The two answers travel together, because the data plane
 * opens one socket and that socket has to be on one card.
 */
data class FlowPlan(
    /** The way out of this flow. */
    val exit: Exit,
    /** The card this flow leaves by, when its program has been given one. */
    val card: Int? = null
)
