package com.sdpong.proxiroute.engine

/**
 * 一条流背后是谁开的。
 *
 * 隧道接管的流量就是本机 App 的流量，所以「谁开的这条连接」是问得出的：
 * 机器知道每个进程的连接，uid 和包名都能拿到。
 *
 * 机器也有答不上来的时候（这条连接不在隧道里）。答不上来的时候这里是
 * 空的，规则不许去猜——猜错就是一条流走错了路。
 */
data class FlowOwner(
    /** 打开这条连接的 uid，机器答得上来的时候才有。 */
    val uid: Int? = null,
    /** 打开这条连接的包名，机器答得上来的时候才有。 */
    val packages: List<String> = emptyList()
)
