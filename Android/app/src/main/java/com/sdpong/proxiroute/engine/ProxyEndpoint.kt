package com.sdpong.proxiroute.engine

/** App 的一个代理，数据面需要的样子。 */
data class ProxyEndpoint(
    val id: String,
    val name: String,
    val type: String,
    val host: String,
    val port: Int,
    val username: String? = null,
    val password: String? = null
) {
    /** 界面上显示的样子。 */
    val label: String
        get() = "${type.uppercase()} $host:$port"
}
