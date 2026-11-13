package com.sdpong.proxiroute.probe

import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

/**
 * One connection sent by hand, to see whether the tunnel catches it and
 * whether the machine can name this app as the one that sent it.
 *
 * A timeout here is the good answer: the tunnel took the packet and dropped
 * it, on purpose. A refusal means the packet went out normally, so the
 * target is not inside the range the tunnel is watching.
 */
object SelfTest {

    fun run(target: String) {
        val host = target.substringBefore('/').trim()
        if (!Regex("^\\d{1,3}(\\.\\d{1,3}){3}$").matches(host)) {
            ProbeRepository.note("自测要填一个 IPv4 地址")
            return
        }
        Thread {
            val outcome = runCatching {
                Socket().use { socket ->
                    socket.connect(InetSocketAddress(InetAddress.getByName(host), 80), 3_000)
                }
            }
            val text = if (outcome.isSuccess) {
                "自测连接成功（没被隧道抓到，目标不在抓取范围里）"
            } else {
                "自测连接已发出，没有回音（被隧道抓走并丢掉了，这正是要看的）"
            }
            ProbeRepository.note(text)
        }.start()
    }
}
