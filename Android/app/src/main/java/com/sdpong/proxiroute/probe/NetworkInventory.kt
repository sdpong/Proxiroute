package com.sdpong.proxiroute.probe

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import java.lang.reflect.Method

/**
 * The networks of the machine and the cards in it.
 *
 * The list of the networks is easy: the system has it. The question that is
 * not easy is which card a cellular network belongs to, and the answer is not
 * in the public parts of the platform: getSubscriptionIds() is there only
 * from Android 15 and it is filled in only for the apps that hold a system
 * permission, and NetworkRequest.Builder.addSubscriptionId() is not public
 * at all.
 *
 * So the probe asks TelephonyManager for the data network of each card, which
 * is a hidden method, and it says plainly when that does not work. What it
 * finds is a mapping that is good enough to bind a socket to a card; what it
 * does not find is a mapping that is good enough to put a name on a network
 * in a list, and the person in front of the screen says that by hand.
 */
class NetworkInventory(private val context: Context) {

    private val connectivity: ConnectivityManager =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    /**
     * Every network the machine has right now.
     *
     * The card of a network comes from one of two places: the data network of
     * the card, when the hidden method can be reached, or the note the person
     * made by hand.
     */
    fun networks(manualCards: Map<Long, Int> = emptyMap()): List<NetworkRow> {
        val cards = sims()
        val byNetwork = cards.mapNotNull { card ->
            card.dataNetwork?.let { it to card }
        }.toMap()

        return runCatching { connectivity.allNetworks.toList() }
            .getOrElse { emptyList() }
            .map { network ->
                val capabilities = runCatching { connectivity.getNetworkCapabilities(network) }.getOrNull()
                val properties = runCatching { connectivity.getLinkProperties(network) }.getOrNull()
                val transports = transportsOf(capabilities)
                val isCellular = capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
                val fromCard = byNetwork[network]
                val manual = manualCards[NetworkId.of(network)]
                // The machine may say which card a network belongs to. It is
                // the truth when it says it, and it stays quiet when this app
                // is not allowed to see it.
                val said = subscriptionIdsOf(capabilities)
                val card = fromCard
                    ?: cards.firstOrNull { it.subscriptionId == manual }
                    ?: cards.firstOrNull { it.subscriptionId == said.firstOrNull() }
                NetworkRow(
                    id = NetworkId.of(network),
                    network = network,
                    transports = transports,
                    interfaceName = properties?.interfaceName,
                    addresses = properties?.linkAddresses.orEmpty().mapNotNull { it.address.hostAddress },
                    isValidated = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true,
                    isMetered = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == false,
                    isCellular = isCellular,
                    isUnrestricted = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED) == true,
                    subscriptionIds = said,
                    ownerUid = ownerUidOf(capabilities),
                    subscriptionId = card?.subscriptionId,
                    cardName = card?.displayName ?: card?.carrierName,
                    mappingSource = when {
                        fromCard != null -> "由卡的数据网络反查"
                        manual != null -> "人工标注"
                        said.isNotEmpty() -> "平台说的"
                        else -> "未识别"
                    }
                )
            }
            .sortedByDescending { it.isCellular }
    }

    /**
     * The cards the machine says this network belongs to.
     *
     * The platform has this from Android 15, but it fills it in only for the
     * apps that are allowed to see it. It is asked for by name so the app can
     * still be built against an older platform.
     */
    private fun subscriptionIdsOf(capabilities: NetworkCapabilities?): List<Int> {
        if (capabilities == null) return emptyList()
        val method = subscriptionIdsMethod ?: return emptyList()
        val answer = runCatching { method.invoke(capabilities) as? Set<*> }.getOrNull() ?: return emptyList()
        return answer.mapNotNull { (it as? Int) }
    }

    /** The app that owns this network, when the network belongs to one. */
    private fun ownerUidOf(capabilities: NetworkCapabilities?): Int? {
        if (capabilities == null) return null
        return runCatching { capabilities.ownerUid }.getOrNull()?.takeIf { it >= 0 }
    }

    private val subscriptionIdsMethod: Method? by lazy {
        runCatching {
            NetworkCapabilities::class.java.getMethod("getSubscriptionIds")
        }.getOrNull()
    }

    /**
     * The ways this network can carry traffic.
     *
     * The platform has getTransportTypes(), but it is not in the public parts
     * of the platform, so the known ones are asked about one by one.
     */
    private fun transportsOf(capabilities: NetworkCapabilities?): List<String> {
        if (capabilities == null) return emptyList()
        val known = listOf(
            NetworkCapabilities.TRANSPORT_WIFI to "WIFI",
            NetworkCapabilities.TRANSPORT_CELLULAR to "CELLULAR",
            NetworkCapabilities.TRANSPORT_ETHERNET to "ETHERNET",
            NetworkCapabilities.TRANSPORT_VPN to "VPN",
            NetworkCapabilities.TRANSPORT_BLUETOOTH to "BLUETOOTH",
            NetworkCapabilities.TRANSPORT_LOWPAN to "LOWPAN",
            NetworkCapabilities.TRANSPORT_USB to "USB",
            NetworkCapabilities.TRANSPORT_THREAD to "THREAD",
            NetworkCapabilities.TRANSPORT_WIFI_AWARE to "WIFI_AWARE"
        )
        return known.filter { (value, _) ->
            runCatching { capabilities.hasTransport(value) }.getOrDefault(false)
        }.map { (_, name) -> name }
    }

    /** The cards of the machine, with the network each of them carries. */
    fun sims(manualCards: Map<Long, Int> = emptyMap()): List<SimRow> {
        val manager = context.getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE)
                as? SubscriptionManager ?: return emptyList()
        val infos = runCatching { manager.activeSubscriptionInfoList }.getOrElse { emptyList() }
            ?: emptyList()

        val linked = manualCards.entries
            .groupBy({ it.value }, { it.key })
            .mapValues { (_, ids) -> ids.sorted() }

        return infos.map { info ->
            val dataNetwork = dataNetworkOf(info.subscriptionId)
            SimRow(
                subscriptionId = info.subscriptionId,
                slotIndex = info.simSlotIndex,
                carrierName = runCatching { info.carrierName?.toString() }.getOrNull(),
                displayName = runCatching { info.displayName?.toString() }.getOrNull(),
                countryIso = runCatching { info.countryIso }.getOrNull(),
                mcc = mccOf(info),
                mnc = mncOf(info),
                dataNetwork = dataNetwork,
                dataNetworkUsable = usableOf(info.subscriptionId),
                linkedNetworkIds = linked[info.subscriptionId].orEmpty(),
                mappingSource = when {
                    dataNetwork != null -> "TelephonyManager.getDataNetwork（隐藏方法）"
                    linked[info.subscriptionId]?.isNotEmpty() == true -> "人工标注"
                    else -> "取不到：需人工标注"
                }
            )
        }
    }

    /**
     * Whether this app may tie a socket to the network of this card.
     *
     * The machine says which card a network belongs to. A network that is
     * marked as unrestricted is ours to use; one that is not belongs to
     * somebody else, and a socket tied to it is refused.
     */
    private fun usableOf(subscriptionId: Int): Boolean? {
        val all = runCatching { connectivity.allNetworks.toList() }.getOrElse { emptyList() }
        val mine = all.mapNotNull { network ->
            val capabilities = runCatching { connectivity.getNetworkCapabilities(network) }.getOrNull()
            val ids = subscriptionIdsOf(capabilities)
            if (ids.contains(subscriptionId)) {
                capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED) == true
            } else {
                null
            }
        }
        return when {
            mine.isEmpty() -> null
            mine.any { it } -> true
            else -> false
        }
    }

    /**
     * The network that carries the data of one card.
     *
     * The method is not in the public parts of the platform, so it is asked
     * for by name. When the platform hides it too, the answer is null and
     * the probe says so.
     */
    private fun dataNetworkOf(subscriptionId: Int): Network? {
        val telephony = context.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
            ?: return null
        val pinned = runCatching { telephony.createForSubscriptionId(subscriptionId) }.getOrNull()
            ?: return null
        val method = dataNetworkMethod ?: return null
        return runCatching { method.invoke(pinned) as? Network }.getOrNull()
    }

    private val dataNetworkMethod: Method? by lazy {
        runCatching {
            TelephonyManager::class.java.getMethod("getDataNetwork")
        }.getOrNull()
    }

    /** Whether the platform will let this app read the cards at all. */
    fun canReadCards(): Boolean {
        val manager = context.getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE)
                as? SubscriptionManager ?: return false
        return runCatching { manager.activeSubscriptionInfoList }.isSuccess
    }

    /**
     * The mobile country code of a card.
     *
     * The old getter gives a number and is on its way out; the new one gives
     * the same thing as text and is there from Android 11.
     */
    private fun mccOf(info: SubscriptionInfo): Int? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            runCatching { info.mccString }.getOrNull()?.toIntOrNull()
        } else {
            @Suppress("DEPRECATION")
            runCatching { info.mcc }.getOrNull()
        }

    /** The mobile network code of a card. */
    private fun mncOf(info: SubscriptionInfo): Int? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            runCatching { info.mncString }.getOrNull()?.toIntOrNull()
        } else {
            @Suppress("DEPRECATION")
            runCatching { info.mnc }.getOrNull()
        }

    /** The addresses of the machine on one network, as the system says them. */
    fun addressesOf(network: Network): List<String> {
        val properties: LinkProperties =
            runCatching { connectivity.getLinkProperties(network) }.getOrNull() ?: return emptyList()
        return properties.linkAddresses.mapNotNull { it.address.hostAddress }
    }

    /** The version of the platform the probe is running on. */
    fun platform(): String = "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})"
}
