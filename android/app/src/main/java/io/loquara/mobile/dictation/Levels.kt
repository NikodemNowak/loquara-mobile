package io.loquara.mobile.dictation

/** How loud a recording was, start to end. However long it gets, it stays as small as that of a few minutes. */
class Levels {
    private val values = FloatArray(MOST)
    private var count = 0

    /** Every value is the loudest of so many levels, */
    private var step = 1

    /** and the last one still lacks some. */
    private var missing = 0

    @Synchronized
    fun add(level: Float) {
        if (missing > 0) {
            missing--
            values[count - 1] = maxOf(values[count - 1], level)
            return
        }
        if (count == MOST) {
            for (index in 0 until MOST / 2) values[index] = maxOf(values[2 * index], values[2 * index + 1])
            count = MOST / 2
            step *= 2
        }
        values[count++] = level
        missing = step - 1
    }

    @Synchronized
    fun toList(): List<Float> = values.asList().subList(0, count).toList()

    companion object {
        const val MOST = 4096
    }
}
