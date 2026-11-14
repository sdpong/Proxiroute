package com.sdpong.proxiroute.core

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import com.sdpong.proxiroute.probe.NetworkId
import java.lang.reflect.Method
import kotlinx.coroutines.delay
import java.util.concurrent.ConcurrentHashMap

/**
 * The networks of the cards, asked for by the card they belong to.
 *
 * A card is not a network. A network is what a card happens to be carrying
 * right now, and it comes and goes with the signal and with the settings of
 * the phone.
 *
 * There is more to it. The network of the second card is not ours to use as
 * soon as we only look at it: the machine keeps it for the apps that are
 * allowed to use that card, and a socket tied to it is refused with EPERM.
 * Looking at the network is not enough — it has to be ours.
 *
 * The way to have it is to ask for it. A request that names the card makes
 * this app the holder of that network, and what the app holds is what the
 * app may tie a socket to. That is the whole trick behind the second axis
 * of the product: one card for what goes straight out, another card for what
 * goes through the proxy.
 */
class CardNetworks(
    context: Context,
    /** What happened, in words. The window and the log want to know. */
    private val onNote: (String) -> Unit = {}
) {

    private val connectivity = context.getSystemService(ConnectivityManager::class.java)

    /** The networks this app asked for, by card. */
    private val held = ConcurrentHashMap<Int, Network>()

    /** The requests that are still alive. A network dies with its request. */
    private val requests = ConcurrentHashMap<Int, ConnectivityManager.NetworkCallback>()

    /** The cards the machine has already refused. Asking again changes nothing. */
    private val refused = ConcurrentHashMap<Int, String>()

    /** The cards whose network was asked for by name. */
    private val asked = ConcurrentHashMap<Int, Boolean>()

    /** The cards whose network was asked for as "any cellular network". */
    private val askedAny = ConcurrentHashMap<Int, Boolean>()

    /**
     * Ask for the network of a card.
     *
     * The network may take a moment to come: the machine has to bring the
     * card up first. The caller asks again later.
     */
    fun ask(card: Int): Network? {
        held[card]?.let { return it }
        refused[card]?.let { return null }
        val request = requestFor(card) ?: return null
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                // A network that belongs to another card is no good: the
                // traffic would leave by the wrong card.
                val owner = subscriptionsOf(network)
                if (owner.isNotEmpty() && card !in owner) {
                    onNote("要来的网是卡 ${owner.joinToString(",")} 的，不是卡 $card 的，不用了")
                    return
                }
                held[card] = network
                onNote("卡 $card 的网来了（${NetworkId.of(network)}）")
            }

            override fun onLost(network: Network) {
                held.remove(card, network)
            }

            override fun onUnavailable() {
                onNote("卡 $card 的网机器说没有")
            }
        }
        if (requests.putIfAbsent(card, callback) != null) return held[card]
        val asked = runCatching { connectivity.requestNetwork(request, callback) }
        if (asked.isFailure) {
            requests.remove(card)
            val reason = asked.exceptionOrNull()?.message ?: "不知道"
            refused[card] = reason
            onNote("卡 $card 要网失败：$reason")
            return null
        }
        onNote("卡 $card 的网已经要了，等它来")
        return held[card]
    }

    /**
     * Ask for any cellular network, and say which card it turned out to be.
     *
     * Some machines do not hand out the network of a card that is named in
     * the request, but they do hand out a cellular network. That one is
     * usable — it belongs to this app — as long as it is the network of the
     * card we wanted. The card of the network that comes back is read from
     * the machine, never guessed.
     */
    fun askAny(card: Int): Network? {
        val request = runCatching {
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
        }.getOrNull() ?: return null
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val owner = subscriptionsOf(network)
                if (owner.isNotEmpty() && card !in owner) {
                    onNote("随便要来的网是卡 ${owner.joinToString(",")} 的，不是卡 $card 的，不用了")
                    return
                }
                held[card] = network
                onNote("卡 $card 的网来了（随便要的，是卡 ${owner.joinToString(",").ifEmpty { "?" } } 的）")
            }

            override fun onLost(network: Network) {
                held.remove(card, network)
            }
        }
        val asked = runCatching { connectivity.requestNetwork(request, callback) }
        if (asked.isFailure) {
            onNote("随便要网失败：${asked.exceptionOrNull()?.message}")
            return null
        }
        return held[card]
    }

    /**
     * The network of a card, as it is right now.
     *
     * The network this app asked for comes first: it is the one this app may
     * tie a socket to. A network that is only there to be looked at is no
     * good for that, and is of no use to us.
     */
    fun networkFor(card: Int): Network? {
        held[card]?.let { return it }
        if (!asked.containsKey(card)) {
            asked[card] = true
            ask(card)
        }
        // 按订阅要来的网也许永远不来（这台机器不给的话）。那就随便要一个
        // 蜂窝网，再看它是谁的：来的是这张卡，就是它。
        if (!askedAny.containsKey(card)) {
            askedAny[card] = true
            askAny(card)
        }
        return held[card]
    }

    /**
     * Wait for the network of a card to come.
     *
     * The machine has to bring the card up first, and that takes a moment.
     * The caller is not interested in a network that is not there yet.
     */
    suspend fun await(card: Int, milliseconds: Long = WAIT_MS): Network? {
        val until = System.currentTimeMillis() + milliseconds
        val halfway = until - milliseconds / 2
        var asked = false
        var askedAny = false
        while (System.currentTimeMillis() < until) {
            networkFor(card)?.let { return it }
            if (!asked) {
                asked = true
                ask(card)
            } else if (!askedAny && System.currentTimeMillis() > halfway) {
                // 有的机器不按订阅给网，就随便要一个蜂窝网，再看它是谁的
                askedAny = true
                askAny(card)
            }
            delay(STEP_MS)
        }
        return held[card]
    }

    /** Let go of the requests. The networks go with them. */
    fun close() {
        requests.values.forEach { callback ->
            runCatching { connectivity.unregisterNetworkCallback(callback) }
        }
        requests.clear()
        held.clear()
        refused.clear()
        asked.clear()
        askedAny.clear()
    }

    /**
     * A request for the network of one card.
     *
     * The request has to ask for the internet: without that the machine
     * keeps the cellular network to itself and never hands one out.
     *
     * The platform has a way of naming the card in a request from Android 15.
     * It is asked for by name so the app can still be built against an older
     * platform: without it the request is for any cellular network, and what
     * comes back may be the network of the card we did not ask for — which is
     * why the card of the network that comes back is always checked.
     */
    private fun requestFor(card: Int): NetworkRequest? {
        val builder = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        val method = setSubscriptionIdsMethod
        if (method == null) {
            onNote("这台机器不会按订阅要网（API 不到 35），要的是随便哪张蜂窝网")
        } else {
            val named = runCatching { method.invoke(builder, setOf(card)) }
            if (named.isFailure) {
                onNote("按订阅要网没成功：${named.exceptionOrNull()?.message}")
            }
        }
        return runCatching { builder.build() }.getOrNull()
    }

    /**
     * The cards a network belongs to, as the machine says.
     *
     * The platform has this from Android 15, but it fills it in only for the
     * apps that are allowed to see it. It is asked for by name so the app can
     * still be built against an older platform.
     */
    private fun subscriptionsOf(network: Network): List<Int> {
        val manager = connectivity
        val capabilities = runCatching { manager.getNetworkCapabilities(network) }.getOrNull()
            ?: return emptyList()
        val method = subscriptionIdsMethod ?: return emptyList()
        val answer = runCatching { method.invoke(capabilities) as? Set<*> }.getOrNull() ?: return emptyList()
        return answer.mapNotNull { (it as? Int) }
    }

    private companion object {
        const val WAIT_MS = 20_000L
        const val STEP_MS = 500L

        val setSubscriptionIdsMethod: Method? by lazy {
            runCatching {
                NetworkRequest.Builder::class.java.getMethod("setSubscriptionIds", Set::class.java)
            }.getOrNull()
        }

        val subscriptionIdsMethod: Method? by lazy {
            runCatching {
                android.net.NetworkCapabilities::class.java.getMethod("getSubscriptionIds")
            }.getOrNull()
        }
    }
}
