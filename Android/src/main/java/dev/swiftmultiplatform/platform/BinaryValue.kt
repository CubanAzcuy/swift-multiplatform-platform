package dev.swiftmultiplatform.platform

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Kotlin's half of SwiftMultiplatformRuntime's BinaryCoder.swift: null, Boolean, Long (Int goes in as Long), Double, String,
 * ByteArray, List and Map with String keys.
 */
object BinaryValue {
    fun encode(value: Any?): ByteArray = ByteArrayOutputStream().also { write(it, value) }.toByteArray()

    /** Null for bytes that are damaged, and for the value null. */
    fun decode(bytes: ByteArray): Any? {
        val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        return runCatching { read(buffer, 0).takeUnless { buffer.hasRemaining() } }.getOrNull()
    }

    private fun number(out: ByteArrayOutputStream, n: Long, size: Int) {
        for (i in 0 until size) out.write((n ushr (8 * i)).toInt() and 0xff)
    }
    private fun blob(out: ByteArrayOutputStream, b: ByteArray) { number(out, b.size.toLong(), 4); out.write(b) }

    private fun write(out: ByteArrayOutputStream, value: Any?) {
        when (value) {
            null -> out.write(0)
            is Boolean -> { out.write(1); out.write(if (value) 1 else 0) }
            is Int -> { out.write(2); number(out, value.toLong(), 8) }
            is Long -> { out.write(2); number(out, value, 8) }
            is Float -> { out.write(3); number(out, value.toDouble().toRawBits(), 8) }
            is Double -> { out.write(3); number(out, value.toRawBits(), 8) }
            is String -> { out.write(4); blob(out, value.toByteArray()) }
            is ByteArray -> { out.write(5); blob(out, value) }
            is List<*> -> { out.write(6); number(out, value.size.toLong(), 4); value.forEach { write(out, it) } }
            is Map<*, *> -> {
                out.write(7); number(out, value.size.toLong(), 4)
                value.entries.sortedBy { it.key as String }.forEach { blob(out, (it.key as String).toByteArray()); write(out, it.value) }
            }
            else -> throw IllegalArgumentException("Can't send a ${value.javaClass.name}")
        }
    }

    private fun blob(b: ByteBuffer): ByteArray {
        val size = b.int
        require(size >= 0 && size <= b.remaining())
        return ByteArray(size).also { b.get(it) }
    }
    private fun count(b: ByteBuffer): Int = b.int.also { require(it >= 0 && it <= b.remaining()) }

    private fun read(b: ByteBuffer, depth: Int): Any? {
        require(depth < 64)
        return when (b.get().toInt()) {
            0 -> null
            1 -> b.get().toInt() != 0
            2 -> b.long
            3 -> Double.fromBits(b.long)
            4 -> String(blob(b))
            5 -> blob(b)
            6 -> List(count(b)) { read(b, depth + 1) }
            7 -> LinkedHashMap<String, Any?>().also { map ->
                repeat(count(b)) { val key = String(blob(b)); map[key] = read(b, depth + 1) }
            }
            else -> throw IllegalArgumentException("Unknown tag")
        }
    }
}
