package com.sdpong.proxiroute.probe

import android.content.Context
import android.net.ConnectivityManager
import android.os.Process
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.net.InetSocketAddress

/**
 * Which app opened a connection.
 *
 * The machine knows: the kernel keeps the connections of every app, and the
 * system has a way to ask who owns one. The way is
 * ConnectivityManager.getConnectionOwnerUid(), and it is not in the public
 * parts of the platform:
 *
 *   - it is there from Android 10;
 *   - only the app that runs the active tunnel may ask, and the answer to
 *     anybody else is a refusal;
 *   - the platform may hide it from the app as well, and then the answer is
 *     that the question cannot be asked.
 *
 * The probe asks it anyway and says which of the three answers it got. That
 * is the whole point of the probe: whether the answer is worth building on
 * depends on the machine, not on what the documentation says.
 */
class UidResolver(private val context: Context) {

    /** The method in the form that takes socket addresses. */
    private val socketForm: Method? by lazy {
        runCatching {
            ConnectivityManager::class.java.getMethod(
                "getConnectionOwnerUid",
                Int::class.javaPrimitiveType,
                InetSocketAddress::class.java,
                InetSocketAddress::class.java
            )
        }.getOrNull()
    }

    /** The method in the form that takes plain addresses. */
    private val addressForm: Method? by lazy {
        runCatching {
            ConnectivityManager::class.java.getMethod(
                "getConnectionOwnerUid",
                Int::class.javaPrimitiveType,
                java.net.InetAddress::class.java,
                java.net.InetAddress::class.java
            )
        }.getOrNull()
    }

    /** Why the last question could not be answered, in words. */
    @Volatile
    var lastFailure: String? = null
        private set

    /** Whether the machine refused because we are not the active tunnel. */
    @Volatile
    private var refused: Boolean = false

    /** Whether the question can be asked at all on this machine. */
    fun supported(): Boolean = socketForm != null || addressForm != null

    /**
     * Who owns the connection between the two places.
     *
     * The protocol is IPPROTO_TCP or IPPROTO_UDP. The local place is the
     * client and the remote place is where the connection was going.
     */
    fun resolve(protocol: Int, local: InetSocketAddress, remote: InetSocketAddress): OwnerAnswer {
        refused = false
        val socketMethod = socketForm
        if (socketMethod != null) {
            val outcome = runCatching { socketMethod.invoke(manager(), protocol, local, remote) }
            val result = outcome.fold(
                onSuccess = { it as? Int },
                onFailure = { failureOf(it) }
            )
            if (result != null) return answerOf(result)
        }

        val addressMethod = addressForm
        if (addressMethod != null && local.address != null && remote.address != null) {
            val outcome = runCatching {
                addressMethod.invoke(manager(), protocol, local.address, remote.address)
            }
            val result = outcome.fold(
                onSuccess = { it as? Int },
                onFailure = { failureOf(it) }
            )
            if (result != null) return answerOf(result)
        }

        // The machine refused: it knows who we are and will not answer. That
        // is not a broken method, it is a policy, and it means the tunnel is
        // not the active one.
        if (refused) {
            ProbeLog.i("归属：机器拒绝了（只有活跃隧道应用能问）")
            return OwnerAnswer.Refused
        }

        lastFailure = if (supported()) {
            "方法存在但两次调用都没有给出答案"
        } else {
            "ConnectivityManager 上没有 getConnectionOwnerUid（被系统隐藏）"
        }
        ProbeLog.i("归属：问不了（$lastFailure）")
        return OwnerAnswer.Unsupported(lastFailure ?: "未知原因")
    }

    private fun manager(): ConnectivityManager =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    /** The answer of the machine, turned into what the probe knows. */
    private fun answerOf(uid: Int): OwnerAnswer {
        if (uid == Process.INVALID_UID || uid < 0) {
            lastFailure = "机器说：这条连接不在隧道里"
            ProbeLog.i("归属：机器说这条连接不在隧道里")
            return OwnerAnswer.Unknown
        }
        val packages = runCatching {
            context.packageManager.getPackagesForUid(uid)
        }.getOrNull().orEmpty().filter { it.isNotBlank() }
        lastFailure = null
        val answer = OwnerAnswer.Known(uid, packages.ifEmpty { listOf("uid:$uid") })
        ProbeLog.i("归属：uid=$uid 包=${answer.packages.joinToString(",")}")
        return answer
    }

    /** The reason a call failed, in words. */
    private fun failureOf(failure: Throwable): Int? {
        val cause = (failure as? InvocationTargetException)?.targetException ?: failure
        refused = cause is SecurityException
        lastFailure = when (cause) {
            is SecurityException -> "机器拒绝：只有当前活跃的隧道应用可以问"
            is NoSuchMethodException -> "方法不在了"
            else -> cause.javaClass.simpleName + ": " + (cause.message ?: "")
        }
        return null
    }
}
