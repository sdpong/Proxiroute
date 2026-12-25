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
        fun tokens(raw: String): List<String> =
            raw.split(',').map { it.trim() }.filter { it.isNotEmpty() }
        EngineRule(
            action = action,
            hosts = tokens(parts.getOrNull(1).orEmpty()),
            ports = tokens(parts.getOrNull(2).orEmpty()),
            packages = tokens(parts.getOrNull(3).orEmpty())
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
