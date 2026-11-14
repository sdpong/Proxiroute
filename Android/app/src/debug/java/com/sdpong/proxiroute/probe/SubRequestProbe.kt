package com.sdpong.proxiroute.probe

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.NetworkSpecifier
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * What the machine is willing to hand out for one card.
 *
 * The second card of a phone is a question the machine answers in its own
 * way. The question has several shapes, and the machine may answer one of
 * them and stay silent about the others:
 *
 *   - a request that names the subscription and asks for a cellular network
 *     with the internet;
 *   - the same, with the capability that says the network is ours to use;
 *   - a request that names the subscription the way the platform's own
 *     network specifier names it.
 *
 * Every shape is put to the test that matters: can a socket be tied to what
 * comes back? A network that arrives and cannot be used is not a card, and
 * the answer has to say so rather than count a network as a card.
 */
class SubRequestProbe(private val context: Context) {

    /** What one attempt found. */
    data class Attempt(
        val name: String,
        /** What the machine did, in words. */
        val answer: String,
        /** Whether a socket could be tied to it and used. */
        val usable: Boolean
    )

    /**
     * Try the shapes of the request, one after the other.
     *
     * Every shape is put to the test that matters: can a socket be tied to
     * what comes back? A network that arrives and cannot be used is not a
     * card, and the answer has to say so rather than count a network as a
     * card.
     *
     * One shape at a time, and the caller says which one: a broadcast that
     * takes a minute and a half is a broadcast the machine kills the app
     * for, and the answer would be lost with the app.
     */
    fun run(subscription: Int, shape: Int = -1): List<Attempt> {
        val manager = context.getSystemService(ConnectivityManager::class.java)
        val attempts = mutableListOf<Attempt>()
        val all = shapes(subscription)

        for ((index, entry) in all.withIndex()) {
            if (shape >= 0 && index != shape) continue
            attempts += tryOne(manager, entry.first, entry.second)
        }
        return attempts
    }

    /** The requests that can be made for one card. */
    private fun shapes(subscription: Int): List<Pair<String, NetworkRequest>> {
        val out = mutableListOf<Pair<String, NetworkRequest>>()

        // 不按订阅，只要一张蜂窝网：机器给不给，看它的心情
        out += "只要蜂窝" to build {
            addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
        }
        // 蜂窝加互联网：不加这个，机器会把那张网留在自己手里
        out += "蜂窝+互联网" to build {
            addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
            addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        }
        // 按订阅点名：平台从 Android 15 起才公开这个名字，
        // 没有它的时候要的就是随便哪张蜂窝网
        out += "蜂窝+互联网+按订阅" to build {
            addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
            addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            namedSubscription(subscription)
        }
        // 再加一句「这张网是可以用的」：机器给第二张卡建网的时候，
        // 有时会把「不受限」这一条摘掉，那样的话网是别人的
        out += "蜂窝+互联网+不受限+按订阅" to build {
            addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
            addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
            namedSubscription(subscription)
        }
        // 用平台自己的规格说话：TelephonyNetworkSpecifier
        out += "蜂窝+互联网+平台规格" to build {
            addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
            addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            platformSpecifier(subscription)
        }
        return out
    }

    /** One request, and what came of it. */
    private fun tryOne(
        manager: ConnectivityManager,
        name: String,
        request: NetworkRequest
    ): Attempt {
        val arrived = CountDownLatch(1)
        var seen: Network? = null
        var refused = false
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                seen = network
                arrived.countDown()
            }

            override fun onUnavailable() {
                refused = true
                arrived.countDown()
            }
        }
        val asked = runCatching { manager.requestNetwork(request, callback) }
        if (asked.isFailure) {
            return Attempt(name, "被拒：${asked.exceptionOrNull()?.message}", false)
        }
        val got = arrived.await(WAIT_SECONDS, TimeUnit.SECONDS)
        val network = seen
        if (!got || network == null) {
            val why = if (refused) "机器说没有" else "等不到"
            return Attempt(name, why, false)
        }
        // 网来了不等于卡能用：socket 绑不上去，这张网就不是我们的
        val answer = runCatching {
            val capabilities = manager.getNetworkCapabilities(network)
            val subscriptionIds = subscriptionsOf(capabilities)
            val text = buildString {
                append("拿到了 ${NetworkId.of(network)}")
                append(" 订阅=${subscriptionIds.joinToString(",").ifEmpty { "没说" }}")
                append(" 有互联网=${capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true}")
                append(" 可用=${capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED) == true}")
                append(" 绑定=${bindAndSay(network)}")
            }
            text
        }.getOrElse { "拿到了网但说不出：${it.message}" }
        runCatching { manager.unregisterNetworkCallback(callback) }
        return Attempt(name, answer, answer.contains("绑定=绑上了"))
    }

    /**
     * Tie a socket to the network and see where it comes out.
     *
     * The address the kernel gives the socket is the proof: two cards have
     * two different local addresses, and the socket gets the one of the card
     * it was tied to.
     */
    private fun bindAndSay(network: Network): String {
        var socket: Socket? = null
        return try {
            socket = Socket()
            network.bindSocket(socket)
            socket.connect(InetSocketAddress(TEST_TARGET, TEST_PORT), CONNECT_TIMEOUT_MS)
            val local = socket.localAddress?.hostAddress ?: "没有地址"
            "绑上了 本地=$local"
        } catch (failure: Throwable) {
            "绑不上 ${failure.javaClass.simpleName}: ${failure.message}"
        } finally {
            runCatching { socket?.close() }
        }
    }

    /** Build a request, and say so if the machine will not take it. */
    private fun build(block: NetworkRequest.Builder.() -> Unit): NetworkRequest {
        val builder = NetworkRequest.Builder()
        runCatching { builder.block() }
        return runCatching { builder.build() }.getOrElse {
            // 建不出来也要有个请求，好让这一条形状有个交代
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .build()
        }
    }

    /**
     * Name the subscription in the request.
     *
     * The platform has this from Android 15. It is asked for by name so the
     * app can still be built against an older platform.
     */
    private fun NetworkRequest.Builder.namedSubscription(subscription: Int) {
        val method = setSubscriptionIds
        if (method == null) {
            ProbeLog.i("这台机器不会按订阅要网（API 不到 35）")
            return
        }
        val named = runCatching { method.invoke(this, setOf(subscription)) }
        if (named.isFailure) {
            ProbeLog.i("按订阅要网没成功：${named.exceptionOrNull()?.message}")
        }
    }

    /**
     * Name the subscription the way the platform's own specifier does.
     *
     * The specifier is a public class with a hidden constructor, so it is
     * built by name. The machine may not let this app near it at all — the
     * hidden API list is enforced from Android 9 on, and a class that is not
     * part of the public surface is exactly what that list is for. The
     * reason is written down, because "this shape did not work" and "this
     * shape was never tried" are two different facts.
     */
    private fun NetworkRequest.Builder.platformSpecifier(subscription: Int) {
        val reason = telephonySpecifier(subscription)
        if (reason.first == null) {
            ProbeLog.i("用平台规格要网：${reason.second}")
            return
        }
        val named = runCatching { setNetworkSpecifier(reason.first) }
        if (named.isFailure) {
            ProbeLog.i("用平台规格要网没成功：${named.exceptionOrNull()?.message}")
        }
    }

    /** The specifier of one subscription, and why there is none. */
    private fun telephonySpecifier(subscription: Int): Pair<NetworkSpecifier?, String> {
        val type = runCatching { Class.forName("android.net.TelephonyNetworkSpecifier") }
        val failure = type.exceptionOrNull()
        if (failure != null) {
            return null to "拿不到这个类（${failure.javaClass.simpleName}: ${failure.message}）"
        }
        val clazz = type.getOrNull() ?: return null to "拿不到这个类"
        val constructor = clazz.declaredConstructors.firstOrNull { candidate ->
            candidate.parameterTypes.size == 1 &&
                candidate.parameterTypes[0] == Int::class.javaPrimitiveType
        }
        if (constructor == null) {
            return null to "这个类没有能用订阅号造出来的构造"
        }
        val built = runCatching {
            constructor.isAccessible = true
            constructor.newInstance(subscription) as NetworkSpecifier
        }
        val specifier = built.getOrNull()
        if (specifier == null) {
            return null to "造不出来（${built.exceptionOrNull()?.message}）"
        }
        return specifier to "用上了"
    }

    /** The cards a network belongs to, as the machine says. */
    private fun subscriptionsOf(capabilities: NetworkCapabilities?): List<Int> {
        val method = subscriptionIds ?: return emptyList()
        val answer = runCatching { method.invoke(capabilities) as? Set<*> }.getOrNull() ?: return emptyList()
        return answer.mapNotNull { (it as? Int) }
    }

    private companion object {
        const val WAIT_SECONDS = 15L
        const val CONNECT_TIMEOUT_MS = 5_000

        /** A place that answers on any network. */
        const val TEST_TARGET = "180.101.51.73"
        const val TEST_PORT = 80

        val setSubscriptionIds: java.lang.reflect.Method? by lazy {
            runCatching {
                NetworkRequest.Builder::class.java.getMethod("setSubscriptionIds", Set::class.java)
            }.getOrNull()
        }

        val subscriptionIds: java.lang.reflect.Method? by lazy {
            runCatching {
                NetworkCapabilities::class.java.getMethod("getSubscriptionIds")
            }.getOrNull()
        }
    }
}
