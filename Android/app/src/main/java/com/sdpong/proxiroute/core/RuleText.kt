package com.sdpong.proxiroute.core

import com.sdpong.proxiroute.engine.EngineRule

/**
 * The rules, as the person writes them.
 *
 * One rule is one line, and the pieces of the line are separated by a bar:
 *
 *     动作|主机|端口|包名
 *
 * The pieces that are left empty match anything. The host is written the
 * way the rules of the other programs are written: "*.example.com" is the
 * whole tree of example.com, the top domain included.
 *
 *     DIRECT||443|
 *     BLOCK|*.ads.example.com||com.example.tracker
 *     DIRECT|*.cn||
 */
object RuleText {

    /** Read the rules out of the lines of the window. */
    fun parse(lines: List<String>): List<EngineRule> = lines.mapNotNull { line ->
        val text = line.trim()
        if (text.isEmpty() || text.startsWith("#")) return@mapNotNull null
        val parts = text.split('|').map { it.trim() }
        val action = parts.getOrNull(0).orEmpty()
        if (action.isEmpty()) return@mapNotNull null
        EngineRule(
            action = action,
            hosts = parts.getOrNull(1).orEmpty().let { if (it.isEmpty()) emptyList() else listOf(it) },
            ports = parts.getOrNull(2).orEmpty().let { if (it.isEmpty()) emptyList() else listOf(it) },
            packages = parts.getOrNull(3).orEmpty().let { if (it.isEmpty()) emptyList() else listOf(it) }
        )
    }

    /** Write the rules back out, one to a line. */
    fun write(rules: List<EngineRule>): List<String> = rules.map { rule ->
        listOf(
            rule.action,
            rule.hosts.joinToString(","),
            rule.ports.joinToString(","),
            rule.packages.joinToString(",")
        ).joinToString("|")
    }
}
