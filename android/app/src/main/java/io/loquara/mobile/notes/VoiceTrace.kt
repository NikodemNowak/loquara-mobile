package io.loquara.mobile.notes

/** The loudness of a recording as a few bars from 0 to 100. */
class VoiceTrace(val bars: ByteArray) {
    override fun equals(other: Any?) = other is VoiceTrace && bars.contentEquals(other.bars)

    override fun hashCode() = bars.contentHashCode()

    companion object {
        const val BARS = 32
        val EMPTY = VoiceTrace(ByteArray(0))

        /** Summarizes [levels], scaled so that the loudest moment reaches the top. */
        fun of(levels: List<Float>): VoiceTrace {
            val loudest = levels.maxOrNull() ?: return EMPTY
            if (loudest <= 0f) return EMPTY
            return VoiceTrace(
                ByteArray(BARS) { bar ->
                    val from = bar * levels.size / BARS
                    val to = ((bar + 1) * levels.size / BARS).coerceAtLeast(from + 1)
                    val peak = levels.subList(from, to).max()
                    (peak / loudest * 100).toInt().toByte()
                }
            )
        }
    }
}
