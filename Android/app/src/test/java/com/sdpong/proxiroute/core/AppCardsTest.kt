package com.sdpong.proxiroute.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The card a program has been given.
 *
 * The tests here are about the writing: a line that says a program and a
 * card, and the answer that line gives about a flow.
 */
class AppCardsTest {

    @Test
    fun `a program with a card of its own leaves by that card`() {
        val cards = mapOf("com.tencent.mm" to 3)
        assertEquals(3, AppCards.cardFor(cards, listOf("com.tencent.mm")))
    }

    @Test
    fun `a program without a card of its own leaves by the card of the gateway`() {
        val cards = mapOf("com.tencent.mm" to 3)
        assertNull(AppCards.cardFor(cards, listOf("com.facebook.katana")))
    }

    @Test
    fun `a program the machine did not name has no card`() {
        assertNull(AppCards.cardFor(mapOf("com.tencent.mm" to 3), emptyList()))
        assertNull(AppCards.cardFor(emptyMap(), listOf("com.tencent.mm")))
    }

    @Test
    fun `a name with a star covers the tree under it`() {
        val cards = mapOf("com.example.*" to 4)
        assertEquals(4, AppCards.cardFor(cards, listOf("com.example.app")))
        assertNull(AppCards.cardFor(cards, listOf("com.other.app")))
    }

    @Test
    fun `the first line that names the program is the one that answers`() {
        val cards = linkedMapOf("com.example.*" to 4, "com.example.app" to 3)
        assertEquals(4, AppCards.cardFor(cards, listOf("com.example.app")))
    }

    @Test
    fun `a line that does not say a card is not a card`() {
        val cards = AppCards.parse(
            listOf(
                "com.tencent.mm=3",
                "com.example.tracker",
                "=4",
                "com.other=not a number",
                "# a comment",
                ""
            )
        )
        assertEquals(mapOf("com.tencent.mm" to 3), cards)
    }

    @Test
    fun `the lines survive a round trip`() {
        val cards = linkedMapOf("com.tencent.mm" to 3, "com.example.*" to 4)
        assertEquals(cards, AppCards.parse(AppCards.write(cards)))
    }

    @Test
    fun `a flow that has a card of its own leaves by it whichever way it goes`() {
        val choice = EgressChoice(directCard = 3, proxyCard = 4)
        val plan = choice.forCard(7)
        assertEquals(7, plan.cardFor(Exit.Direct))
        assertEquals(7, plan.cardFor(Exit.Proxy("h", 1080, "socks5")))
    }

    @Test
    fun `a flow without a card of its own leaves by the card of the gateway`() {
        val choice = EgressChoice(directCard = 3, proxyCard = 4)
        val plan = choice.forCard(null)
        assertEquals(3, plan.cardFor(Exit.Direct))
        assertEquals(4, plan.cardFor(Exit.Proxy("h", 1080, "socks5")))
    }
}
