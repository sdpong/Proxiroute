package com.sdpong.proxiroute.core

/**
 * Which card the traffic of a program leaves by.
 *
 * This is the second axis of the gateway, seen from the side of the program
 * instead of the side of the rule: the rules say which way a flow goes
 * (straight out, through a proxy, blocked), and this says which card it
 * leaves by when it goes.
 *
 * The card is named by its subscription, the same way the two ways out of
 * the gateway are named: a network comes and goes with the signal and with
 * the settings of the phone, a card does not.
 *
 * The programs are named by their package names. A name may end with a star,
 * and then it covers the tree under it: "com.example.*" is every app whose
 * name starts with "com.example.".
 *
 * The order of the lines is the order of the answers: the first line that
 * names the program of a flow is the one that says which card it leaves by.
 * Two lines that both name it are a mistake in the writing, and the first
 * one wins so that the answer does not depend on how the map was built.
 */
object AppCards {

    /**
     * The card the traffic of these packages leaves by.
     *
     * Null means nobody has been given a card for this program, and the
     * flow leaves by the card the gateway uses for everything else.
     */
    fun cardFor(cards: Map<String, Int>, packages: List<String>): Int? {
        if (cards.isEmpty() || packages.isEmpty()) return null
        for ((pattern, card) in cards) {
            if (packages.any { matches(pattern, it) }) return card
        }
        return null
    }

    /** Whether a name covers a package. */
    fun matches(pattern: String, pkg: String): Boolean {
        val p = pattern.trim()
        if (p.isEmpty()) return false
        if (p == pkg) return true
        if (p.endsWith("*")) return pkg.startsWith(p.dropLast(1))
        return false
    }

    /**
     * Read the lines of the window: one program and one card on a line.
     *
     * A line that does not say a card is not a card, and a line that says
     * something that is not a number is not a card either. Both are left out
     * rather than guessed at.
     */
    fun parse(lines: List<String>): Map<String, Int> {
        val out = LinkedHashMap<String, Int>()
        for (line in lines) {
            val text = line.trim()
            if (text.isEmpty() || text.startsWith("#")) continue
            val parts = text.split('=', limit = 2)
            if (parts.size != 2) continue
            val name = parts[0].trim()
            val card = parts[1].trim().toIntOrNull() ?: continue
            if (name.isEmpty()) continue
            out[name] = card
        }
        return out
    }

    /** Write the lines back out, one program on a line. */
    fun write(cards: Map<String, Int>): List<String> =
        cards.map { (name, card) -> "$name=$card" }
}
