package com.sdpong.proxiroute.profile

/**
 * WP15: a small, dependency-free JSON reader/writer for profile exchange.
 *
 * The Android unit tests run on a plain JVM, where android.jar's org.json is
 * a stub, so profile parsing keeps its own parser. Maps keep string keys and
 * the writer sorts keys so the same document gives the same bytes.
 */
object MiniJson {
    class ParseException(message: String) : Exception(message)

    fun parse(text: String): Any? {
        val parser = Parser(text)
        val value = parser.value()
        parser.skipWhitespace()
        if (!parser.atEnd()) throw ParseException("trailing characters after JSON value")
        return value
    }

    fun write(value: Any?, pretty: Boolean = true): String {
        val sb = StringBuilder()
        Writer(sb, pretty).value(value, 0)
        return sb.toString()
    }

    private class Parser(private val text: String) {
        private var pos = 0

        fun atEnd(): Boolean = pos >= text.length

        fun skipWhitespace() {
            while (pos < text.length && text[pos].let { it == ' ' || it == '\n' || it == '\r' || it == '\t' }) pos++
        }

        fun value(): Any? {
            skipWhitespace()
            if (pos >= text.length) throw ParseException("unexpected end of JSON")
            return when (val c = text[pos]) {
                '{' -> objectValue()
                '[' -> arrayValue()
                '"' -> stringValue()
                't' -> literal("true", true)
                'f' -> literal("false", false)
                'n' -> literal("null", null)
                else -> {
                    if (c == '-' || c.isDigit()) numberValue()
                    else throw ParseException("unexpected character '$c'")
                }
            }
        }

        private fun literal(word: String, value: Any?): Any? {
            if (!text.startsWith(word, pos)) throw ParseException("invalid literal")
            pos += word.length
            return value
        }

        private fun objectValue(): Map<String, Any?> {
            pos++ // {
            val out = LinkedHashMap<String, Any?>()
            skipWhitespace()
            if (pos < text.length && text[pos] == '}') { pos++; return out }
            while (true) {
                skipWhitespace()
                if (pos >= text.length || text[pos] != '"') throw ParseException("object key must be a string")
                val key = stringValue()
                skipWhitespace()
                if (pos >= text.length || text[pos] != ':') throw ParseException("missing ':'")
                pos++
                out[key] = value()
                skipWhitespace()
                if (pos >= text.length) throw ParseException("unclosed object")
                when (text[pos]) {
                    ',' -> pos++
                    '}' -> { pos++; return out }
                    else -> throw ParseException("expected ',' or '}'")
                }
            }
        }

        private fun arrayValue(): List<Any?> {
            pos++ // [
            val out = ArrayList<Any?>()
            skipWhitespace()
            if (pos < text.length && text[pos] == ']') { pos++; return out }
            while (true) {
                out.add(value())
                skipWhitespace()
                if (pos >= text.length) throw ParseException("unclosed array")
                when (text[pos]) {
                    ',' -> pos++
                    ']' -> { pos++; return out }
                    else -> throw ParseException("expected ',' or ']'")
                }
            }
        }

        private fun stringValue(): String {
            pos++ // "
            val sb = StringBuilder()
            while (pos < text.length) {
                val c = text[pos++]
                when (c) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        if (pos >= text.length) throw ParseException("unterminated escape")
                        when (val e = text[pos++]) {
                            '"' -> sb.append('"')
                            '\\' -> sb.append('\\')
                            '/' -> sb.append('/')
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> {
                                if (pos + 4 > text.length) throw ParseException("bad unicode escape")
                                val hex = text.substring(pos, pos + 4)
                                val code = hex.toIntOrNull(16) ?: throw ParseException("bad unicode escape")
                                sb.append(code.toChar())
                                pos += 4
                            }
                            else -> throw ParseException("unknown escape '\\$e'")
                        }
                    }
                    else -> sb.append(c)
                }
            }
            throw ParseException("unterminated string")
        }

        private fun numberValue(): Any {
            val start = pos
            if (pos < text.length && text[pos] == '-') pos++
            while (pos < text.length && text[pos].isDigit()) pos++
            var isDouble = false
            if (pos < text.length && text[pos] == '.') {
                isDouble = true; pos++
                while (pos < text.length && text[pos].isDigit()) pos++
            }
            if (pos < text.length && (text[pos] == 'e' || text[pos] == 'E')) {
                isDouble = true; pos++
                if (pos < text.length && (text[pos] == '+' || text[pos] == '-')) pos++
                while (pos < text.length && text[pos].isDigit()) pos++
            }
            val raw = text.substring(start, pos)
            if (raw.isEmpty() || raw == "-") throw ParseException("invalid number")
            return if (isDouble) raw.toDoubleOrNull() ?: throw ParseException("invalid number")
            else raw.toLongOrNull() ?: raw.toDoubleOrNull() ?: throw ParseException("invalid number")
        }
    }

    private class Writer(private val sb: StringBuilder, private val pretty: Boolean) {
        fun value(value: Any?, depth: Int) {
            when (value) {
                null -> sb.append("null")
                is Boolean -> sb.append(if (value) "true" else "false")
                is String -> string(value)
                is Number -> {
                    val d = value.toDouble()
                    if (value is Float || value is Double) {
                        if (d.isNaN() || d.isInfinite()) sb.append("null") else sb.append(d)
                    } else {
                        sb.append(value.toLong())
                    }
                }
                is Map<*, *> -> objectValue(value, depth)
                is Iterable<*> -> arrayValue(value.toList(), depth)
                is Array<*> -> arrayValue(value.toList(), depth)
                else -> string(value.toString())
            }
        }

        private fun objectValue(map: Map<*, *>, depth: Int) {
            if (map.isEmpty()) { sb.append("{}"); return }
            sb.append('{')
            val entries = map.entries.sortedBy { it.key.toString() }
            entries.forEachIndexed { index, entry ->
                if (index > 0) sb.append(',')
                newline(depth + 1)
                string(entry.key.toString())
                sb.append(if (pretty) ": " else ":")
                value(entry.value, depth + 1)
            }
            newline(depth)
            sb.append('}')
        }

        private fun arrayValue(list: List<*>, depth: Int) {
            if (list.isEmpty()) { sb.append("[]"); return }
            sb.append('[')
            list.forEachIndexed { index, item ->
                if (index > 0) sb.append(',')
                newline(depth + 1)
                value(item, depth + 1)
            }
            newline(depth)
            sb.append(']')
        }

        private fun newline(depth: Int) {
            if (!pretty) return
            sb.append('\n')
            repeat(depth) { sb.append("  ") }
        }

        private fun string(text: String) {
            sb.append('"')
            for (c in text) {
                when (c) {
                    '"' -> sb.append("\\\"")
                    '\\' -> sb.append("\\\\")
                    '\n' -> sb.append("\\n")
                    '\r' -> sb.append("\\r")
                    '\t' -> sb.append("\\t")
                    '\b' -> sb.append("\\b")
                    '\u000C' -> sb.append("\\f")
                    else -> if (c < ' ') sb.append("\\u%04x".format(c.code)) else sb.append(c)
                }
            }
            sb.append('"')
        }
    }
}
