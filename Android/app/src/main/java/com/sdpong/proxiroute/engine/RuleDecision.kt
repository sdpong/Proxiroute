package com.sdpong.proxiroute.engine

/** 引擎定了什么，以及为什么。 */
data class RuleDecision(
    val upstream: RuleUpstream,
    /** 定下来的那条规则的动作。 */
    val action: String? = null,
    /** 流量为什么没能按规则说的走。 */
    val note: String? = null
)
