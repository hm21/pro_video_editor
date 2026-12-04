package ch.waio.pro_video_editor.src.features.render.helpers

/**
 * A stretch of time over which the same groups of a run of layers show: from
 * [startUs] up to, but not including, [endUs] (`Long.MAX_VALUE` = until the
 * end). [groups] are their indexes in the run, bottom first.
 */
internal data class LayerSlice(
    val startUs: Long,
    val endUs: Long,
    val groups: List<Int>,
)

/**
 * [startUs] to [endUs] (`-1` = from the start / until the end) as a range on
 * one scale, from `0` up to `Long.MAX_VALUE`, or `null` when it shows no frame
 * (see [isEmptyTimeRange]).
 */
internal fun shownTimeRange(startUs: Long, endUs: Long): LongRange? {
    if (isEmptyTimeRange(startUs, endUs)) return null
    val start = if (startUs == -1L) 0L else startUs
    val end = if (endUs == -1L) Long.MAX_VALUE else endUs
    return start until end
}

/**
 * The groups of [ranges]: indexes in a row whose ranges are the same, each as
 * the range of its first index (see [shownTimeRange]). A range that shows no
 * frame starts no group and joins none, and is left out.
 *
 * A group is drawn as one picture, so layers that only ever show together cost
 * one decode however many there are.
 */
internal fun sameRangeGroups(ranges: List<LongRange?>): List<IntRange> {
    val groups = mutableListOf<IntRange>()
    var index = 0
    while (index < ranges.size) {
        val range = ranges[index]
        if (range == null) {
            index++
            continue
        }
        var end = index + 1
        while (end < ranges.size && ranges[end] == range) end++
        groups += index until end
        index = end
    }
    return groups
}

/**
 * Splits [ranges] (see [shownTimeRange]) into the slices over which the same of
 * them show, in time order. A slice changes wherever one of them starts or
 * ends; a time none of them covers makes no slice.
 */
internal fun layerSlices(ranges: List<LongRange>): List<LayerSlice> {
    val bounds = sortedSetOf<Long>()
    for (range in ranges) {
        bounds += range.first
        bounds += range.last + 1
    }
    val slices = mutableListOf<LayerSlice>()
    var start: Long? = null
    for (bound in bounds) {
        val from = start
        start = bound
        if (from == null) continue
        val shown = ranges.indices.filter { from in ranges[it] }
        if (shown.isNotEmpty()) slices += LayerSlice(from, bound, shown)
    }
    return slices
}

/** The index of the slice of [slices] that [timeUs] falls in, or `-1`. */
internal fun sliceAt(slices: List<LayerSlice>, timeUs: Long): Int {
    var low = 0
    var high = slices.size - 1
    while (low <= high) {
        val mid = (low + high) ushr 1
        val slice = slices[mid]
        when {
            timeUs < slice.startUs -> high = mid - 1
            timeUs >= slice.endUs -> low = mid + 1
            else -> return mid
        }
    }
    return -1
}

/**
 * The pictures of the groups of a sliced run, built as their slice comes on
 * screen.
 *
 * The pictures a slice showed are kept for the next one while they fit in
 * [budgetBytes], so a group that stays on screen across many slices, a
 * background behind a drawing that changes every frame, is built once. A kept
 * picture is released as soon as a slice no longer shows it. A group whose
 * picture does not build is left out from then on.
 */
internal class SlicePictures<T : Any>(
    private val budgetBytes: Long,
    private val build: (group: Int) -> T?,
    private val sizeOf: (T) -> Long,
    private val release: (T) -> Unit,
) {
    private val kept = LinkedHashMap<Int, T>()
    private val failed = HashSet<Int>()

    /**
     * Hands [draw] the picture of each of [groups] that builds, bottom first.
     * A picture is only valid during its call.
     */
    fun forEach(groups: List<Int>, draw: (T) -> Unit) {
        // Freed before the new ones are built, so the two never add up.
        val gone = kept.keys.filter { it !in groups }
        for (group in gone) release(kept.remove(group)!!)
        var keptBytes = kept.values.sumOf(sizeOf)

        for (group in groups) {
            if (group in failed) continue
            val held = kept[group]
            if (held != null) {
                draw(held)
                continue
            }
            val picture = build(group)
            if (picture == null) {
                failed += group
                continue
            }
            var keep = false
            try {
                draw(picture)
                val size = sizeOf(picture)
                keep = keptBytes + size <= budgetBytes
                if (keep) {
                    kept[group] = picture
                    keptBytes += size
                }
            } finally {
                if (!keep) release(picture)
            }
        }
    }

    /** Releases every kept picture. */
    fun releaseAll() {
        kept.values.forEach(release)
        kept.clear()
    }
}
