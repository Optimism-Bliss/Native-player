package io.github.optimismbliss.torbox_strm_player

import android.os.Handler
import android.os.Looper
import android.text.Html
import android.text.SpannableStringBuilder
import androidx.annotation.OptIn
import androidx.media3.common.text.Cue
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.SubtitleView

/**
 * SRT / VTT subtitles of the server or of this device, also while a translation is still growing. ExoPlayer takes
 * another subtitle only by opening the film again, a stop of seconds each time; these are drawn by the app itself, over
 * the picture and in the same style, and can be moved in time. The lines come ready from Dart (subtitle_cues.dart).
 */
@OptIn(UnstableApi::class)
class ExternalSubtitles(val view: SubtitleView, private val position: () -> Long) {
    class Line(val start: Long, val end: Long, val text: String, val top: Boolean)

    var label: String? = null
        private set
    var language: String? = null
        private set

    /// Time t of the subtitle is shown at speed · t + delayMs, as mpv's `sub-speed` and `sub-delay`.
    var delayMs = 0L
    var speed = 1.0

    val loaded get() = lines.isNotEmpty()

    /// Switched on: a line shows when it is due.
    var visible = false
        set(value) {
            field = value
            handler.removeCallbacks(tick)
            if (value) tick.run() else draw(emptyList())
        }

    private var lines = emptyList<Line>()
    private var shown = emptyList<Line>()
    private val handler = Handler(Looper.getMainLooper())

    private val tick = object : Runnable {
        override fun run() {
            val t = ((position() - delayMs) / speed).toLong()
            draw(lines.filter { it.start <= t && t < it.end })
            handler.postDelayed(this, 50)
        }
    }

    fun load(lines: List<Line>, label: String?, language: String?) {
        this.lines = lines
        this.label = label
        this.language = language
        visible = true
    }

    fun clear() {
        visible = false
        lines = emptyList()
    }

    private fun draw(now: List<Line>) {
        if (now == shown) return
        shown = now
        // lines due at the same time go into one block: SubtitleView would draw them over each other
        val (top, bottom) = now.partition { it.top }
        view.setCues(
            listOfNotNull(
                block(top)?.setLine(0.05f, Cue.LINE_TYPE_FRACTION)?.setLineAnchor(Cue.ANCHOR_TYPE_START)?.build(),
                block(bottom)?.build(),
            )
        )
    }

    private fun block(lines: List<Line>): Cue.Builder? {
        if (lines.isEmpty()) return null
        val text = SpannableStringBuilder()
        for (l in lines) {
            if (text.isNotEmpty()) text.append('\n')
            text.append(Html.fromHtml(l.text.replace("\n", "<br>"), Html.FROM_HTML_MODE_LEGACY))
        }
        return Cue.Builder().setText(text)
    }
}
