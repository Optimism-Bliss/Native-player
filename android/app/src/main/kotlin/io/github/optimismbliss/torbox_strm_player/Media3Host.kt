package io.github.optimismbliss.torbox_strm_player

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.hardware.display.DisplayManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Display
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DecoderReuseEvaluation
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.ts.TsExtractor
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.PlayerView
import androidx.media3.ui.SubtitleView
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.peerless2012.ass.media.kt.buildWithAssSupport
import io.github.peerless2012.ass.media.type.AssRenderType
import java.util.Locale

/**
 * Android TV: Media3 ExoPlayer behind the Flutter UI (channel `torboxstrm/media3`).
 *
 * The PlayerView (a SurfaceView) is added under the FlutterView in MainActivity's content; on TVs
 * the Flutter surface is transparent and on top (MainActivity.getTransparencyMode), so the app's
 * own Flutter player controls are drawn over a picture that goes straight from the hardware
 * decoder to the display. Dart side: lib/player/media3_player.dart (a media_kit PlatformPlayer).
 */
@OptIn(UnstableApi::class)
class Media3Host(private val activity: Activity, private val channel: MethodChannel) {
    private var player: ExoPlayer? = null
    private var view: PlayerView? = null

    /// Subtitles the app draws itself, and whether they were on when the subtitles were switched off.
    private var ownSubs: ExternalSubtitles? = null
    private var ownSubsWereOn = false
    private val handler = Handler(Looper.getMainLooper())
    private var url: String? = null
    private var pendingTextId: String? = null
    private var subCount = 0
    private var matchFrameRate = false
    private var matchedFps = 0f
    private var headerFps = 0f

    /// Where the film is to go on, until it can jump there: to the key frame before it. Given as the start of the film
    /// instead, ExoPlayer decodes everything from that key frame to the very frame first, which takes a TV box seconds.
    private var resumeAt: Long? = null
    private var originalModeId: Int? = null
    private var videoDecoder = ""
    private var dropped = 0L
    private var released = true

    // HDR10 / Dolby Vision (HdrSupport.kt): what the decoder is given and what it reported
    private var dvPolicy: DvPolicy? = null
    private var inputColor: Map<String, Any?> = emptyMap()
    private var decoderSoftware = false

    private val tick = object : Runnable {
        override fun run() {
            sendState()
            handler.postDelayed(this, 500)
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val p = player
        if (call.method != "create" && (p == null || released)) {
            result.success(null)
            return
        }
        when (call.method) {
            "create" -> {
                create(call.arguments as? Map<*, *> ?: emptyMap<String, Any>())
                result.success(true)
            }
            "open" -> {
                val u = call.argument<String>("url") ?: return result.error("args", "url", null)
                url = u
                dropExternal()
                subCount = 0
                pendingTextId = null
                matchedFps = 0f
                dropped = 0
                inputColor = emptyMap()
                headerFps = 0f
                // the file's own Dolby Vision record (container probe in Dart); it may still be on its way ("header")
                val hint = dvHint(call.argument<Map<String, Any?>>("dv"))
                dvPolicy?.reset(hintLater = hint == null && call.argument<Boolean>("dvLater") == true)
                if (hint != null) dvPolicy?.give(hint)
                resumeAt = (call.argument<Number>("startMs") ?: 0).toLong().takeIf { it > 0 }
                p!!.setMediaItem(MediaItem.Builder().setUri(u).build())
                p.prepare()
                p.playWhenReady = call.argument<Boolean>("play") != false
                result.success(null)
            }
            "header" -> {
                dvPolicy?.give(dvHint(call.argument<Map<String, Any?>>("dv")))
                headerFps = (call.argument<Number>("fps") ?: 0).toFloat()
                matchRate()
                result.success(null)
            }
            "stop" -> { resumeAt = null; p!!.stop(); p.clearMediaItems(); dropExternal(); result.success(null) }
            "play" -> { if (p!!.playbackState == Player.STATE_ENDED) p.seekTo(0); p.play(); result.success(null) }
            "pause" -> { pause(); result.success(null) }
            "seek" -> {
                // rough: the key frame before it will do, a few seconds earlier but there much sooner
                resumeAt = null
                p!!.setSeekParameters(if (call.argument<Boolean>("rough") == true) SeekParameters.PREVIOUS_SYNC else SeekParameters.EXACT)
                p.seekTo((call.argument<Number>("ms") ?: 0).toLong().coerceAtLeast(0))
                result.success(null)
            }
            "volume" -> { p!!.volume = ((call.argument<Number>("value") ?: 100).toFloat() / 100f).coerceIn(0f, 1f); result.success(null) }
            "rate" -> { p!!.playbackParameters = PlaybackParameters((call.argument<Number>("value") ?: 1).toFloat()); result.success(null) }
            "track" -> {
                val type = if (call.argument<String>("type") == "audio") C.TRACK_TYPE_AUDIO else C.TRACK_TYPE_TEXT
                result.success(selectTrack(type, call.argument<String>("id") ?: ""))
            }
            "subOff" -> {
                ownSubsWereOn = ownSubs?.visible == true
                ownSubs?.visible = false
                p!!.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
                    .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).build()
                sendState()
                result.success(null)
            }
            "subAuto" -> {
                if (ownSubsWereOn) {
                    showExternal()
                } else {
                    p!!.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
                        .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false).clearOverridesOfType(C.TRACK_TYPE_TEXT).build()
                    sendState()
                }
                result.success(null)
            }
            "addSub" -> result.success(addSubtitle(call))
            "extSub" -> { loadExternal(call); result.success(null) }
            "subPlace" -> {
                ownSubs?.let {
                    it.delayMs = (call.argument<Number>("delayMs") ?: 0).toLong()
                    it.speed = (call.argument<Number>("speed") ?: 1.0).toDouble()
                }
                // 100 = the usual place at the bottom, as mpv's sub-pos
                val raised = 1f - (call.argument<Number>("pos") ?: 100).toFloat() / 100f
                for (v in subtitleViews()) v.setBottomPaddingFraction(0.06f + raised.coerceIn(0f, 0.85f))
                result.success(null)
            }
            "fit" -> {
                view?.resizeMode = when (call.argument<String>("mode")) {
                    "fill" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
                    "zoom" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                    else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
                }
                result.success(null)
            }
            "subStyle" -> { applySubStyle(call); result.success(null) }
            "release" -> { release(); result.success(null) }
            else -> result.notImplemented()
        }
    }

    private fun log(line: String) = handler.post { channel.invokeMethod("log", line) }

    /// Null: no Dolby Vision, or not readable.
    private fun dvHint(d: Map<*, *>?): DvPolicy.Hint? {
        val profile = (d?.get("profile") as? Number)?.toInt() ?: return null
        return DvPolicy.Hint(profile, (d["level"] as? Number)?.toInt() ?: 0, (d["blCompat"] as? Number)?.toInt())
    }

    private fun create(args: Map<*, *>) {
        if (!released) release()
        released = false
        matchFrameRate = args["matchFrameRate"] == true
        val tunneling = args["tunneling"] == true
        val bufferMb = (args["bufferMb"] as? Number)?.toInt() ?: 0
        val langs = { k: String -> listOf(args[k] as? String ?: "", "vi", "en").filter { it.isNotEmpty() }.distinct().toTypedArray() }

        val lowRam = (activity.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).isLowRamDevice
        val extractors = DefaultExtractorsFactory()
            .setTsExtractorTimestampSearchBytes(
                if (lowRam) TsExtractor.TS_PACKET_SIZE * 1800 else TsExtractor.DEFAULT_TIMESTAMP_SEARCH_BYTES
            )
            .setConstantBitrateSeekingEnabled(true)
            .setConstantBitrateSeekingAlwaysEnabled(true)
        // /s/<key> on the server redirects to the TorBox CDN (other host, maybe https)
        val http = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setUserAgent("TorBoxSTRM-TV")
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(30_000)
        val policy = DvPolicy(activity) { log(it) }
        dvPolicy = policy
        val renderers = DvAwareRenderersFactory(activity, policy)
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)
            .setEnableDecoderFallback(true)
        val selector = DefaultTrackSelector(activity).apply {
            setParameters(
                buildUponParameters()
                    .setAudioOffloadPreferences(
                        TrackSelectionParameters.AudioOffloadPreferences.DEFAULT.buildUpon()
                            .setAudioOffloadMode(TrackSelectionParameters.AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_ENABLED)
                            .build()
                    )
                    .setTunnelingEnabled(tunneling)
                    .setPreferredAudioLanguages(*langs("audioLang"))
                    .setPreferredTextLanguages(*langs("subLang"))
                    .setAllowInvalidateSelectionsOnRendererCapabilitiesChange(true)
            )
        }
        val load = DefaultLoadControl.Builder()
            // starts with one second of film at hand (ExoPlayer's own default); after running dry it waits for more
            .setBufferDurationsMs(30_000, 120_000, 1_000, 5_000)
            .setTargetBufferBytes(
                if (bufferMb > 0) bufferMb * 1024 * 1024 else if (lowRam) 48 * 1024 * 1024 else 96 * 1024 * 1024
            )
            .setPrioritizeTimeOverSizeThresholds(false)
            .build()
        val p = ExoPlayer.Builder(activity)
            .setTrackSelector(selector)
            .setLoadControl(load)
            .setAudioAttributes(
                AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(),
                true,
            )
            .setHandleAudioBecomingNoisy(true)
            .setVideoScalingMode(C.VIDEO_SCALING_MODE_SCALE_TO_FIT)
            .buildWithAssSupport(
                activity,
                renderType = AssRenderType.CUES,
                dataSourceFactory = DefaultDataSource.Factory(activity, http),
                extractorsFactory = extractors,
                renderersFactory = renderers,
            )
        p.addListener(listener)
        p.addAnalyticsListener(analytics)
        player = p

        val v = PlayerView(activity).apply {
            player = p
            useController = false
            isFocusable = false
            isFocusableInTouchMode = false
            setShutterBackgroundColor(Color.BLACK)
            setBackgroundColor(Color.BLACK)
            resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
            setShowBuffering(PlayerView.SHOW_BUFFERING_NEVER)
        }
        val fill = { FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT) }
        ownSubs = ExternalSubtitles(SubtitleView(activity)) { p.currentPosition }.also { v.addView(it.view, fill()) }
        // under the FlutterView: the transparent Flutter surface draws the controls on top
        val content = activity.findViewById<FrameLayout>(android.R.id.content)
        content.addView(v, 0, fill())
        view = v
        for (s in subtitleViews()) {
            s.setApplyEmbeddedFontSizes(false)
            s.setFractionalTextSize(0.055f)
            s.setBottomPaddingFraction(0.06f)
            s.setStyle(
                CaptionStyleCompat(
                    Color.WHITE, Color.TRANSPARENT, Color.TRANSPARENT,
                    CaptionStyleCompat.EDGE_TYPE_OUTLINE, Color.BLACK, Typeface.DEFAULT_BOLD,
                )
            )
        }
        log("media3: created (tunneling ${if (tunneling) "on" else "off"}, buffer ${if (bufferMb > 0) "$bufferMb MB" else "auto"})")
        handler.post(tick)
    }

    /// Also when the app is not on screen any more.
    fun pause() {
        playAfterSwitch = false
        player?.pause()
    }

    fun release() {
        if (released) return
        released = true
        handler.removeCallbacks(tick)
        dropExternal()
        ownSubs = null
        player?.let {
            it.removeListener(listener)
            it.release()
        }
        player = null
        view?.let { (it.parent as? ViewGroup)?.removeView(it) }
        view = null
        originalModeId?.let { setMode(it) }
        originalModeId = null
    }

    // ---------------- events ----------------

    private val listener = object : Player.Listener {
        override fun onPlaybackStateChanged(state: Int) {
            if (state == Player.STATE_READY) log("media3: ready, ${describeTracks()}")
            sendState()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) = sendState()

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) = sendState()

        override fun onPlaybackSuppressionReasonChanged(playbackSuppressionReason: Int) = sendState()

        override fun onTracksChanged(tracks: Tracks) {
            val pending = pendingTextId
            val p = player ?: return
            // the key frames of the film are known from here on
            if (!tracks.isEmpty) resumeAt?.let {
                resumeAt = null
                p.setSeekParameters(SeekParameters.PREVIOUS_SYNC)
                p.seekTo(it)
            }
            reportUndecodable(tracks)
            if (pending != null) {
                for (g in tracks.groups) {
                    if (g.type != C.TRACK_TYPE_TEXT) continue
                    for (t in 0 until g.length) {
                        if (g.getTrackFormat(t).id?.contains(pending) == true) {
                            pendingTextId = null
                            p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
                                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                                .setOverrideForType(TrackSelectionOverride(g.mediaTrackGroup, t))
                                .build()
                        }
                    }
                }
            }
            matchRate()
            sendState()
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) = sendState()

        override fun onPlayerError(error: PlaybackException) {
            val blocked = dvPolicy?.blocked
            val message = if (blocked != null) "DOLBY_VISION_UNSUPPORTED: $blocked"
            else "${error.errorCodeName}: ${error.cause?.message ?: error.message}"
            log("media3: error $message")
            // the Dart controller reopens the link (renews an expired CDN link) or shows the message
            handler.post { channel.invokeMethod("error", message) }
        }
    }

    private val analytics = object : AnalyticsListener {
        override fun onVideoDecoderInitialized(
            eventTime: AnalyticsListener.EventTime, decoderName: String,
            initializedTimestampMs: Long, initializationDurationMs: Long,
        ) {
            videoDecoder = decoderName
            decoderSoftware = HdrSupport.isSoftwareDecoder(decoderName)
            log("media3: video decoder $decoderName (${if (decoderSoftware) "phần mềm" else "phần cứng"})")
        }

        override fun onAudioDecoderInitialized(
            eventTime: AnalyticsListener.EventTime, decoderName: String,
            initializedTimestampMs: Long, initializationDurationMs: Long,
        ) {
            log("media3: audio decoder $decoderName")
        }

        override fun onDroppedVideoFrames(eventTime: AnalyticsListener.EventTime, droppedFrames: Int, elapsedMs: Long) {
            dropped += droppedFrames
        }

        override fun onVideoInputFormatChanged(
            eventTime: AnalyticsListener.EventTime, format: Format, decoderReuseEvaluation: DecoderReuseEvaluation?,
        ) {
            inputColor = HdrSupport.describeColor(format)
            log("media3: video input ${inputColor["mime"]} ${inputColor["codecs"] ?: ""} primaries=${inputColor["primaries"]} " +
                "transfer=${inputColor["transfer"]} range=${inputColor["range"]} depth=${inputColor["bitDepth"]} " +
                "maxCLL=${inputColor["maxCll"]} maxFALL=${inputColor["maxFall"]}")
        }
    }

    /// The film has a picture, but no decoder here takes it: ExoPlayer would go on with the sound alone.
    private fun reportUndecodable(tracks: Tracks) {
        if (!tracks.containsType(C.TRACK_TYPE_VIDEO) || tracks.isTypeSupported(C.TRACK_TYPE_VIDEO, true)) return
        val f = tracks.groups.first { it.type == C.TRACK_TYPE_VIDEO }.getTrackFormat(0)
        val message = dvPolicy?.blocked?.let { "DOLBY_VISION_UNSUPPORTED: $it" }
            ?: "VIDEO_UNSUPPORTED: ${codec(f) ?: ""} ${f.width}x${f.height}"
        log("media3: $message")
        player?.pause()
        handler.post { channel.invokeMethod("error", message) }
    }

    private fun selectedVideoFormat(): Format? {
        val p = player ?: return null
        for (g in p.currentTracks.groups) {
            if (g.type != C.TRACK_TYPE_VIDEO) continue
            for (t in 0 until g.length) if (g.isTrackSelected(t)) return g.getTrackFormat(t)
        }
        return null
    }

    private fun describeTracks(): String {
        val p = player ?: return ""
        val parts = ArrayList<String>()
        for (g in p.currentTracks.groups) {
            for (t in 0 until g.length) {
                if (!g.isTrackSelected(t)) continue
                val f = g.getTrackFormat(t)
                when (g.type) {
                    C.TRACK_TYPE_VIDEO -> parts += "video ${f.sampleMimeType} ${f.width}x${f.height}" +
                        (if (f.frameRate > 0) " %.3f fps".format(Locale.ROOT, f.frameRate) else "")
                    C.TRACK_TYPE_AUDIO -> parts += "audio ${f.sampleMimeType} ${f.channelCount}ch"
                    C.TRACK_TYPE_TEXT -> parts += "sub ${f.sampleMimeType ?: f.codecs}"
                }
            }
        }
        return parts.joinToString(", ").ifEmpty { "no tracks" }
    }

    /// What the viewer asked for, also while the film waits for data or after an error (mpv's `pause` is the same):
    /// Dart takes "not playing" for a press on pause.
    private fun wantsToPlay(p: Player): Boolean = p.playWhenReady &&
        p.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_NONE &&
        when (p.playbackState) {
            Player.STATE_IDLE -> p.playerError != null
            Player.STATE_ENDED -> false
            else -> true
        }

    private fun sendState() {
        val p = player ?: return
        if (released) return
        val playing = wantsToPlay(p)
        // on pause the TV may show its screen saver
        view?.keepScreenOn = playing
        val duration = p.duration.let { if (it == C.TIME_UNSET) 0L else it }
        val v = p.videoSize
        val video = selectedVideoFormat()
        channel.invokeMethod(
            "state",
            mapOf(
                "position" to (resumeAt ?: p.currentPosition.coerceAtLeast(0)),
                "duration" to duration,
                "buffered" to p.bufferedPosition.coerceAtLeast(0),
                "playing" to playing,
                "buffering" to (p.playbackState == Player.STATE_BUFFERING),
                "ended" to (p.playbackState == Player.STATE_ENDED),
                "volume" to (p.volume * 100).toDouble(),
                "rate" to p.playbackParameters.speed.toDouble(),
                "width" to (if (v.width > 0) v.width else null),
                "height" to (if (v.height > 0) v.height else null),
                "audio" to tracksOf(C.TRACK_TYPE_AUDIO),
                "subs" to tracksOf(C.TRACK_TYPE_TEXT),
                "video" to tracksOf(C.TRACK_TYPE_VIDEO),
                "subsOff" to (ownSubs?.visible != true && p.trackSelectionParameters.disabledTrackTypes.contains(C.TRACK_TYPE_TEXT)),
                "videoDecoder" to videoDecoder,
                "container" to (video?.containerMimeType ?: ""),
                "dropped" to dropped,
                "hdr" to mapOf(
                    "input" to inputColor,
                    "dvNote" to (dvPolicy?.note ?: ""),
                    "blocked" to dvPolicy?.blocked,
                    "software" to decoderSoftware,
                ),
                "fps" to (video?.frameRate?.takeIf { it > 0 }?.toDouble()),
            ),
        )
    }

    private fun tracksOf(type: Int): List<Map<String, Any?>> {
        val p = player ?: return emptyList()
        val out = ArrayList<Map<String, Any?>>()
        p.currentTracks.groups.forEachIndexed { gi, g ->
            if (g.type != type) return@forEachIndexed
            for (t in 0 until g.length) {
                if (!g.isTrackSupported(t, true)) continue
                val f = g.getTrackFormat(t)
                out += mapOf(
                    "id" to "$gi:$t",
                    "title" to f.label,
                    "language" to f.language?.takeIf { it != "und" },
                    "codec" to codec(f),
                    "channels" to (if (f.channelCount > 0) f.channelCount else null),
                    "width" to (if (f.width > 0) f.width else null),
                    "height" to (if (f.height > 0) f.height else null),
                    "fps" to (if (f.frameRate > 0) f.frameRate.toDouble() else null),
                    "selected" to g.isTrackSelected(t),
                    "default" to ((f.selectionFlags and C.SELECTION_FLAG_DEFAULT) != 0),
                )
            }
        }
        ownSubs?.takeIf { type == C.TRACK_TYPE_TEXT && it.loaded }?.let {
            out += mapOf(
                "id" to EXTERNAL, "title" to it.label, "language" to it.language, "codec" to "subrip", "selected" to it.visible,
            )
        }
        return out
    }

    /// mpv-style codec names, which the app's labels already know.
    private fun codec(f: Format): String? = when (f.sampleMimeType) {
        MimeTypes.VIDEO_H264 -> "h264"
        MimeTypes.VIDEO_H265 -> "hevc"
        MimeTypes.VIDEO_AV1 -> "av1"
        MimeTypes.VIDEO_VP9 -> "vp9"
        MimeTypes.VIDEO_DOLBY_VISION -> "hevc"
        MimeTypes.AUDIO_AC3 -> "ac3"
        MimeTypes.AUDIO_E_AC3, MimeTypes.AUDIO_E_AC3_JOC -> "eac3"
        MimeTypes.AUDIO_DTS, MimeTypes.AUDIO_DTS_EXPRESS -> "dts"
        MimeTypes.AUDIO_DTS_HD -> "dts"
        MimeTypes.AUDIO_TRUEHD -> "truehd"
        MimeTypes.AUDIO_AAC -> "aac"
        MimeTypes.AUDIO_OPUS -> "opus"
        MimeTypes.AUDIO_FLAC -> "flac"
        MimeTypes.AUDIO_MPEG -> "mp3"
        MimeTypes.TEXT_SSA -> "ass"
        MimeTypes.APPLICATION_SUBRIP -> "subrip"
        MimeTypes.APPLICATION_PGS -> "hdmv_pgs_subtitle"
        MimeTypes.TEXT_VTT -> "webvtt"
        MimeTypes.APPLICATION_VOBSUB -> "dvd_subtitle"
        else -> f.sampleMimeType?.substringAfter('/')
    }

    private fun selectTrack(type: Int, id: String): Boolean {
        val p = player ?: return false
        if (id == EXTERNAL) return showExternal()
        val parts = id.split(":")
        val gi = parts.getOrNull(0)?.toIntOrNull() ?: return false
        val ti = parts.getOrNull(1)?.toIntOrNull() ?: return false
        val g = p.currentTracks.groups.getOrNull(gi) ?: return false
        if (g.type != type || ti >= g.length) return false
        if (type == C.TRACK_TYPE_TEXT) ownSubs?.visible = false
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(type, false)
            .setOverrideForType(TrackSelectionOverride(g.mediaTrackGroup, ti))
            .build()
        return true
    }

    private fun subtitleViews(): List<SubtitleView> = listOfNotNull(view?.subtitleView, ownSubs?.view)

    /// Lines of an SRT / VTT subtitle, in place of the one before.
    private fun loadExternal(call: MethodCall) {
        val starts = call.argument<LongArray>("starts") ?: return
        val ends = call.argument<LongArray>("ends") ?: return
        val texts = call.argument<List<String>>("texts") ?: return
        val top = call.argument<List<Boolean>>("top") ?: return
        ownSubs?.load(
            texts.indices.map { ExternalSubtitles.Line(starts[it], ends[it], texts[it], top[it]) },
            call.argument<String>("label"), call.argument<String>("lang"),
        )
        showExternal()
    }

    private fun showExternal(): Boolean {
        val p = player ?: return false
        val ext = ownSubs?.takeIf { it.loaded } ?: return false
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).build()
        ext.visible = true
        ownSubsWereOn = false
        sendState()
        return true
    }

    private fun dropExternal() {
        ownSubsWereOn = false
        val ext = ownSubs ?: return
        // the subtitles of the next film are chosen as usual
        if (ext.visible) {
            player?.let {
                it.trackSelectionParameters = it.trackSelectionParameters.buildUpon()
                    .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false).build()
            }
        }
        ext.clear()
    }

    /// A styled subtitle (ASS) of the server or this device: added to the item, then selected. ExoPlayer opens the film
    /// again for it.
    private fun addSubtitle(call: MethodCall): Boolean {
        val p = player ?: return false
        val uri = call.argument<String>("uri") ?: return false
        val item = p.currentMediaItem ?: return false
        val id = "ext${++subCount}"
        val config = MediaItem.SubtitleConfiguration.Builder(Uri.parse(uri))
            .setId(id)
            .setMimeType(call.argument<String>("mime") ?: MimeTypes.APPLICATION_SUBRIP)
            .setLanguage(call.argument<String>("lang"))
            .setLabel(call.argument<String>("label"))
            .build()
        val keep = item.localConfiguration?.subtitleConfigurations.orEmpty()
        val pos = p.currentPosition
        val playing = p.playWhenReady
        ownSubs?.visible = false
        ownSubsWereOn = false
        pendingTextId = id
        p.setMediaItem(item.buildUpon().setSubtitleConfigurations(keep + config).build(), pos)
        p.prepare()
        p.playWhenReady = playing
        return true
    }

    private fun applySubStyle(call: MethodCall) {
        val scale = (call.argument<Number>("scale") ?: 1.0).toFloat()
        val color = (call.argument<Number>("color") ?: 0xFFFFFFFF).toLong().toInt()
        val box = call.argument<Boolean>("box") == true
        // 0xB0 translucent, 0xFF solid (also hides subtitles burned into the picture)
        val boxAlpha = (call.argument<Number>("boxAlpha") ?: 0xB0).toInt().coerceIn(0, 255)
        val bold = call.argument<Boolean>("bold") != false
        val border = (call.argument<Number>("border") ?: 3).toFloat()
        // bundled Vietnamese-friendly typeface (Flutter asset), bold file when "bold" is on
        val asset = (if (bold) call.argument<String>("fontBold") else null) ?: call.argument<String>("font")
        val face = asset?.let { a ->
            typefaces.getOrPut(a) { runCatching { Typeface.createFromAsset(activity.assets, a) }.getOrNull() }
        } ?: if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        val style = CaptionStyleCompat(
            color,
            if (box) (boxAlpha shl 24) else Color.TRANSPARENT,
            Color.TRANSPARENT,
            if (border > 0 && !box) CaptionStyleCompat.EDGE_TYPE_OUTLINE else CaptionStyleCompat.EDGE_TYPE_NONE,
            Color.BLACK,
            face,
        )
        for (v in subtitleViews()) {
            v.setFractionalTextSize(0.055f * scale)
            v.setStyle(style)
        }
    }

    private val typefaces = HashMap<String, Typeface?>()

    // ---------------- frame-rate matching ----------------

    /// The film goes on once the display has switched, unless it was paused meanwhile.
    private var playAfterSwitch = false

    @Suppress("DEPRECATION")
    private fun currentDisplay(): Display? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) activity.display else activity.windowManager.defaultDisplay

    /// Once per film. Media3 finds the frame rate of an MP4 itself, that of an MKV is known from the header Dart has read.
    private fun matchRate() {
        if (!matchFrameRate) return
        val fps = selectedVideoFormat()?.frameRate?.takeIf { it > 10f } ?: headerFps
        if (fps <= 10f || Math.abs(fps - matchedFps) < 0.05f) return
        matchedFps = fps
        applyFrameRate(fps)
    }

    /// Same resolution, refresh rate a whole multiple of the film's; playback pauses while the TV switches.
    private fun applyFrameRate(fps: Float) {
        val display = currentDisplay() ?: return
        val current = display.mode
        val target = display.supportedModes
            .filter { it.physicalWidth == current.physicalWidth && it.physicalHeight == current.physicalHeight }
            .filter {
                val k = it.refreshRate / fps
                val n = Math.round(k)
                n >= 1 && Math.abs(k - n) < 0.005f * n
            }
            .minByOrNull { it.refreshRate }
        log(
            "frame rate: film %.3f fps, display %.2f Hz -> %s".format(
                Locale.ROOT, fps, current.refreshRate,
                target?.let { "%.2f Hz".format(Locale.ROOT, it.refreshRate) } ?: "no matching mode",
            )
        )
        if (target == null || target.modeId == current.modeId) return
        if (originalModeId == null) originalModeId = current.modeId
        val p = player ?: return
        playAfterSwitch = p.playWhenReady
        p.playWhenReady = false
        setMode(target.modeId) {
            handler.postDelayed({ if (playAfterSwitch && !released) player?.playWhenReady = true }, 2000)
        }
    }

    private fun setMode(modeId: Int, done: (() -> Unit)? = null) {
        val dm = activity.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        val displayId = currentDisplay()?.displayId ?: Display.DEFAULT_DISPLAY
        var finished = false
        lateinit var l: DisplayManager.DisplayListener
        val complete = {
            if (!finished) {
                finished = true
                dm.unregisterDisplayListener(l)
                done?.invoke()
            }
        }
        l = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(id: Int) {}
            override fun onDisplayRemoved(id: Int) {}
            override fun onDisplayChanged(id: Int) {
                if (id == displayId) complete()
            }
        }
        dm.registerDisplayListener(l, handler)
        val attrs = activity.window.attributes
        attrs.preferredDisplayModeId = modeId
        activity.window.attributes = attrs
        handler.postDelayed({ complete() }, 5000)
    }

    private companion object {
        /// Track id of [ownSubs] towards Dart; the others are `group:track`.
        const val EXTERNAL = "external"
    }
}
