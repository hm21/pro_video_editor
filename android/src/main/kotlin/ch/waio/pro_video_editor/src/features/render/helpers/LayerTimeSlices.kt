package ch.waio.pro_video_editor.src.features.render.helpers

/**
 * A stretch of time over which the same groups of a run of layers show: from
 * [startUs] up to, but not including, [endUs] (`Long.MAX_VALUE` = until the
 * end). [groups] are their indexes in the run's groups, bottom first.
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
 * The groups of [ranges] (see [shownTimeRange]): indexes in a row whose ranges
 * are the same. A range that shows no frame joins no group and does not split
 * one either, since nothing of it is drawn in between.
 *
 * A group is drawn as one picture, so layers that only ever show together cost
 * one decode however many there are.
 */
internal fun sameRangeGroups(ranges: List<LongRange?>): List<List<Int>> {
    val groups = mutableListOf<MutableList<Int>>()
    var groupRange: LongRange? = null
    for ((index, range) in ranges.withIndex()) {
        if (range == null) continue
        if (groups.isNotEmpty() && range == groupRange) {
            groups.last() += index
        } else {
            groups += mutableListOf(index)
            groupRange = range
        }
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

/** How a run of static layers is drawn; see [staticRunPlan]. */
internal sealed interface StaticRunPlan {
    /** None of the layers shows a frame. */
    data object NeverShown : StaticRunPlan

    /** Only the layer at [index] shows; it is drawn on its own. */
    data class OneLayer(val index: Int) : StaticRunPlan

    /** The layers at [indexes] all show over one range; drawn into one image once. */
    data class OneImage(val indexes: List<Int>) : StaticRunPlan

    /**
     * The run shows over different ranges; drawn [slices] by slice. [groups]
     * are the layer indexes of each group the slices count in. [startUs] to
     * [endUs] is when the run shows anything (`-1` = from the start / until
     * the end).
     */
    data class Sliced(
        val groups: List<List<Int>>,
        val slices: List<LayerSlice>,
        val startUs: Long,
        val endUs: Long,
    ) : StaticRunPlan
}

/** How a run of static layers shown over [ranges] (see [shownTimeRange]) is drawn. */
internal fun staticRunPlan(ranges: List<LongRange?>): StaticRunPlan {
    val groups = sameRangeGroups(ranges)
    return when {
        groups.isEmpty() -> StaticRunPlan.NeverShown
        groups.size == 1 && groups[0].size == 1 -> StaticRunPlan.OneLayer(groups[0][0])
        groups.size == 1 -> StaticRunPlan.OneImage(groups[0])
        else -> {
            val slices = layerSlices(groups.map { ranges[it.first()]!! })
            StaticRunPlan.Sliced(
                groups = groups,
                slices = slices,
                startUs = slices.first().startUs.takeIf { it > 0L } ?: -1L,
                endUs = slices.last().endUs.takeIf { it != Long.MAX_VALUE } ?: -1L,
            )
        }
    }
}

/**
 * What drawing a slice takes: whether the image is cleared first, and the
 * groups drawn onto it, bottom first.
 */
internal data class SliceDrawing(val clear: Boolean, val groups: List<Int>)

/**
 * How to draw a slice of [next] groups into an image that holds [drawn]
 * (`null` = nothing to build on). When [drawn] is the bottom of [next], as
 * when layers build up one after another, only the groups added on top are
 * drawn; otherwise the image is cleared and every group drawn.
 */
internal fun sliceDrawing(drawn: List<Int>?, next: List<Int>): SliceDrawing {
    if (drawn != null && next.size >= drawn.size && next.subList(0, drawn.size) == drawn) {
        return SliceDrawing(clear = false, groups = next.subList(drawn.size, next.size))
    }
    return SliceDrawing(clear = true, groups = next)
}

/**
 * The pictures of the groups of a sliced run, built as their slice comes on
 * screen.
 *
 * A picture is kept only for a group the next slice shows as well, and only
 * while the kept pictures fit in [budgetBytes], so a group that stays on screen
 * across many slices, a background behind a drawing that changes every frame,
 * is built once, and one shown for a single slice is not kept at all. A picture
 * to keep is first made as small as it can be by [fit], which returns it or a
 * smaller copy; a copy replaces it, which is then released. A group whose
 * picture does not build is left out from then on.
 */
internal class SlicePictures<T : Any>(
    private val budgetBytes: Long,
    private val build: (group: Int) -> T?,
    private val sizeOf: (T) -> Long,
    private val release: (T) -> Unit,
    private val fit: (T) -> T = { it },
) {
    private val kept = LinkedHashMap<Int, T>()
    private val failed = HashSet<Int>()

    /**
     * Hands [draw] the picture of each of [groups] that builds, bottom first,
     * and keeps those of the groups in [keep], the groups of the next slice.
     * A kept picture of a group in neither is released before any picture is
     * built, so the two never add up. A picture is only valid during its call.
     */
    fun forEach(groups: List<Int>, keep: Collection<Int>, draw: (T) -> Unit) {
        val keepSet = keep.toHashSet()
        val gone = kept.keys.filter { it !in keepSet && it !in groups }
        for (group in gone) release(kept.remove(group)!!)
        var keptBytes = kept.values.sumOf(sizeOf)

        for (group in groups) {
            if (group in failed) continue
            val held = kept[group]
            if (held != null) {
                draw(held)
                if (group !in keepSet) {
                    kept.remove(group)
                    keptBytes -= sizeOf(held)
                    release(held)
                }
                continue
            }
            val picture = build(group)
            if (picture == null) {
                failed += group
                continue
            }
            var owned = picture
            var keepIt = false
            try {
                draw(owned)
                if (group in keepSet) {
                    val fitted = fit(owned)
                    if (fitted !== owned) {
                        release(owned)
                        owned = fitted
                    }
                    val size = sizeOf(owned)
                    keepIt = keptBytes + size <= budgetBytes
                    if (keepIt) {
                        kept[group] = owned
                        keptBytes += size
                    }
                }
            } finally {
                if (!keepIt) release(owned)
            }
        }
    }

    /** Releases every kept picture. */
    fun releaseAll() {
        kept.values.forEach(release)
        kept.clear()
    }
}
