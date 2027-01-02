package io.github.optimismbliss.torbox_strm_player

import android.app.Activity
import android.content.Context
import android.hardware.display.DisplayManager
import android.media.MediaCodecList
import android.media.MediaCrypto
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Display
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.ColorInfo
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.RendererCapabilities
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo as M3CodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer
import androidx.media3.exoplayer.video.VideoRendererEventListener

/**
 * HDR10 / Dolby Vision support for the Media3 player (policy mirrored in lib/player/hdr/hdr_pipeline.dart,
 * documented in docs/hdr-dolby-vision.md).
 *
 * Why this exists: Media3 1.11.1 has no base-layer fallback for Dolby Vision profile 7
 * (androidx/media#3486): with no DV decoder for the profile it falls back to *any* DV decoder, which
 * decodes the stream as another profile (grey, washed-out HDR). [DvPolicy] decides per stream what the
 * decoder is given; [DvAwareRenderersFactory] applies it and changes nothing for any other format.
 */
object HdrSupport {
    private val DV_CODECS = Regex("^(dvhe|dvh1|dvav|dva1|dav1)\\.(\\d{2})\\.(\\d{2})")

    class Dv(val profile: Int, val level: Int)

    /** `dvhe.07.06` -> profile 7, level 6. */
    fun dvOf(codecs: String?): Dv? {
        val m = DV_CODECS.find(codecs ?: return null) ?: return null
        return Dv(m.groupValues[2].toInt(), m.groupValues[3].toInt())
    }

    /** MediaCodecInfo.CodecProfileLevel.DolbyVisionProfile* bit -> the profile number of `dvhe.PP`. */
    private fun profileNumber(bit: Int): Int? = when (bit) {
        16 -> 4 // DvheDtr
        32 -> 5 // DvheStn
        128 -> 7 // DvheDtb
        256 -> 8 // DvheSt
        512 -> 9 // DvavSe
        1024 -> 10 // Dvav110 (AV1)
        else -> null
    }

    private val DV_TYPES = listOf("video/dolby-vision", "video/dv_hevc", "video/hevcdv")

    /** Dolby Vision profile numbers some decoder of this device reports (hardware or not). */
    fun dvDecoderProfiles(): Set<Int> {
        val out = HashSet<Int>()
        try {
            for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
                if (info.isEncoder) continue
                for (t in info.supportedTypes) {
                    if (DV_TYPES.none { it.equals(t, ignoreCase = true) }) continue
                    for (pl in info.getCapabilitiesForType(t).profileLevels) profileNumber(pl.profile)?.let { out.add(it) }
                }
            }
        } catch (_: Throwable) {
        }
        return out
    }

    /** An HEVC decoder that does Main10 (needed to play a DV base layer as HDR10 / HLG). */
    fun hevcMain10Decoder(): Boolean {
        try {
            for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
                if (info.isEncoder) continue
                if (info.supportedTypes.none { it.equals("video/hevc", ignoreCase = true) }) continue
                for (pl in info.getCapabilitiesForType("video/hevc").profileLevels) {
                    // 2 Main10, 4096 Main10HDR10, 8192 Main10HDR10Plus
                    if (pl.profile == 2 || pl.profile == 4096 || pl.profile == 8192) return true
                }
            }
        } catch (_: Throwable) {
            return true // cannot tell: do not block
        }
        return false
    }

    private fun display(context: Context): Display? =
        (context.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager)?.getDisplay(Display.DEFAULT_DISPLAY)

    /** HDR types the connected display reports: 1 Dolby Vision, 2 HDR10, 3 HLG, 4 HDR10+. */
    @Suppress("DEPRECATION")
    fun displayHdrTypes(context: Context): Set<Int> {
        val out = HashSet<Int>()
        try {
            val d = display(context) ?: return out
            if (Build.VERSION.SDK_INT >= 34) d.mode.supportedHdrTypes.forEach { out.add(it) }
            d.hdrCapabilities?.supportedHdrTypes?.forEach { out.add(it) }
        } catch (_: Throwable) {
        }
        return out
    }

    fun displayDolbyVision(context: Context): Boolean = displayHdrTypes(context).contains(1)

    /** Map for Dart: [DeviceHdrCaps.fromMap]. */
    @Suppress("DEPRECATION")
    fun query(activity: Activity): Map<String, Any?> {
        val types = displayHdrTypes(activity)
        val lum = try {
            display(activity)?.hdrCapabilities?.desiredMaxLuminance?.takeIf { it > 0 }?.toDouble()
        } catch (_: Throwable) {
            null
        }
        return mapOf(
            "dv" to types.contains(1),
            "hdr10" to types.contains(2),
            "hlg" to types.contains(3),
            "hdr10plus" to types.contains(4),
            "dvProfiles" to dvDecoderProfiles().sorted(),
            "hevcHdr10" to hevcMain10Decoder(),
            "maxLuminance" to lum,
        )
    }

    /** Colour signalling of a video format, as the decoder gets it (diagnostics). */
    fun describeColor(f: Format): Map<String, Any?> {
        val c = f.colorInfo
        val info = c?.hdrStaticInfo
        // CTA-861.3 static metadata as MediaFormat carries it: type, 3 primaries, white point, max/min
        // display luminance, MaxCLL, MaxFALL (little-endian 16-bit)
        fun u16(i: Int) = if (info != null && info.size >= i + 2) (info[i].toInt() and 0xFF) or ((info[i + 1].toInt() and 0xFF) shl 8) else null
        return mapOf(
            "mime" to f.sampleMimeType,
            "codecs" to f.codecs,
            "primaries" to when (c?.colorSpace) {
                C.COLOR_SPACE_BT2020 -> "bt.2020"
                C.COLOR_SPACE_BT709 -> "bt.709"
                C.COLOR_SPACE_BT601 -> "bt.601"
                else -> null
            },
            "transfer" to when (c?.colorTransfer) {
                C.COLOR_TRANSFER_ST2084 -> "pq"
                C.COLOR_TRANSFER_HLG -> "hlg"
                C.COLOR_TRANSFER_SDR, C.COLOR_TRANSFER_GAMMA_2_2, C.COLOR_TRANSFER_LINEAR -> "sdr"
                else -> null
            },
            "range" to when (c?.colorRange) {
                C.COLOR_RANGE_LIMITED -> "limited"
                C.COLOR_RANGE_FULL -> "full"
                else -> null
            },
            "bitDepth" to c?.lumaBitdepth?.takeIf { it > 0 },
            "staticInfo" to (info != null),
            "masterMaxLum" to u16(17),
            "maxCll" to u16(21),
            "maxFall" to u16(23),
        )
    }

    /** Decoder names that are software decoders (diagnostics: HW or SW). */
    fun isSoftwareDecoder(name: String): Boolean {
        val n = name.lowercase()
        return n.startsWith("omx.google.") || n.startsWith("c2.android.") || n.contains(".sw.") || n.endsWith(".sw")
    }
}

/**
 * What the decoder is given for a Dolby Vision stream.
 * - A DV decoder supports the profile (and the display shows DV, or there is no base layer): the DV stream.
 * - No usable DV decoder, profile with a compatible base layer (4, 7, 8, 9, 10 with compat id != 0): the HEVC / AVC /
 *   AV1 base layer, carried as the same stream (decoders ignore the RPU and enhancement-layer NAL units). The base
 *   layer keeps its own colour signalling (PQ/BT.2020 for HDR10-compatible ones), which is filled in from the
 *   configuration record's compatibility id only where the container left it blank.
 * - Profile 5 (IPTPQc2, no base layer) with no DV decoder: blocked. Never HDR10, never "RPU stripped".
 * Anything that is not Dolby Vision passes through untouched.
 */
@OptIn(UnstableApi::class)
class DvPolicy(private val context: Context, private val log: (String) -> Unit) {
    /** From the container's dvcC/dvvC (Dart probe): authoritative compat id. */
    class Hint(val profile: Int, val level: Int, val blCompat: Int?)

    sealed class Plan {
        object Passthrough : Plan()
        class Native(val reason: String) : Plan()
        class Base(val format: Format, val reason: String) : Plan()
        class Blocked(val reason: String) : Plan()
    }

    @Volatile var hint: Hint? = null
    @Volatile var enabled = true
    @Volatile var note = ""
    @Volatile var blocked: String? = null
    private val nativeProfiles by lazy { HdrSupport.dvDecoderProfiles() }
    private val hevc10 by lazy { HdrSupport.hevcMain10Decoder() }
    private val displayDv by lazy { HdrSupport.displayDolbyVision(context) }

    /// Open until the container has been read: Dart does that beside the player, which has started already.
    @Volatile private var reading: CountDownLatch? = null

    /// [hintLater]: [give] follows.
    fun reset(hintLater: Boolean) {
        hint = null
        note = ""
        blocked = null
        reading = if (hintLater) CountDownLatch(1) else null
    }

    fun give(h: Hint?) {
        hint = h
        reading?.countDown()
    }

    fun plan(f: Format): Plan {
        if (!enabled || f.sampleMimeType != MimeTypes.VIDEO_DOLBY_VISION) return Plan.Passthrough
        val dv = HdrSupport.dvOf(f.codecs) ?: return Plan.Passthrough
        val profile = dv.profile
        // only these leave open what the base layer is; asked on the playback thread, at most once per film
        if (hint == null && profile >= 8 && Looper.myLooper() != Looper.getMainLooper()) {
            reading?.await(1200, TimeUnit.MILLISECONDS)
            reading = null
        }
        val compat = hint?.takeIf { it.profile == profile }?.blCompat ?: when (profile) {
            5 -> 0
            7 -> 6
            else -> null
        }
        val baseMime = when (profile) {
            4, 7, 8 -> MimeTypes.VIDEO_H265
            9 -> MimeTypes.VIDEO_H264
            10 -> MimeTypes.VIDEO_AV1
            else -> null
        }
        val hasBase = compat != 0 && baseMime != null
        val label = String.format(Locale.ROOT, "dvhe.%02d.%02d", profile, dv.level)
        if (profile in nativeProfiles && (displayDv || !hasBase)) {
            return Plan.Native("$label: bộ giải mã DV hỗ trợ profile $profile")
        }
        val why = if (nativeProfiles.isEmpty()) "máy không có bộ giải mã DV" else "bộ giải mã DV không hỗ trợ profile $profile" +
            (if (profile in nativeProfiles) " cho màn hình này" else "")
        if (!hasBase || baseMime == null) {
            return Plan.Blocked("$label không có lớp nền tương thích HDR10/SDR (IPTPQc2) và $why")
        }
        if (baseMime == MimeTypes.VIDEO_H265 && !hevc10) {
            return Plan.Blocked("$label: máy không có bộ giải mã HEVC Main10 để phát lớp nền")
        }
        // colour signalling of the base layer, from the compat id when the container did not give it
        val transfer = when (compat) {
            1, 6 -> C.COLOR_TRANSFER_ST2084
            4 -> C.COLOR_TRANSFER_HLG
            else -> null
        }
        val b = f.buildUpon().setSampleMimeType(baseMime).setCodecs(null)
        val ci = f.colorInfo
        if (transfer != null && (ci == null || ci.colorTransfer == Format.NO_VALUE)) {
            val builder = ci?.buildUpon() ?: ColorInfo.Builder()
            b.setColorInfo(
                builder.setColorSpace(C.COLOR_SPACE_BT2020)
                    .setColorTransfer(transfer)
                    .setColorRange(if (ci == null || ci.colorRange == Format.NO_VALUE) C.COLOR_RANGE_LIMITED else ci.colorRange)
                    .build()
            )
        }
        val kind = when (compat) {
            1, 6 -> "HDR10"
            4 -> "HLG"
            2 -> "SDR"
            else -> "tín hiệu riêng của lớp nền"
        }
        return Plan.Base(b.build(), "$label → $baseMime, lớp nền $kind (compat ${compat ?: "?"}); $why")
    }

    /** The format for support checks and codec configuration. */
    fun effective(f: Format): Format {
        val p = plan(f)
        report(p)
        return if (p is Plan.Base) p.format else f
    }

    fun isBlocked(f: Format): Boolean = plan(f).let { report(it); it is Plan.Blocked }

    private fun report(p: Plan) {
        val text = when (p) {
            is Plan.Passthrough -> return
            is Plan.Native -> "native: ${p.reason}"
            is Plan.Base -> "lớp nền: ${p.reason}"
            is Plan.Blocked -> "chặn: ${p.reason}"
        }
        if (text != note) {
            note = text
            blocked = (p as? Plan.Blocked)?.reason
            log("media3: Dolby Vision $text")
        }
    }
}

@OptIn(UnstableApi::class)
class DvAwareRenderersFactory(context: Context, private val policy: DvPolicy) : DefaultRenderersFactory(context) {
    override fun buildVideoRenderers(
        context: Context,
        extensionRendererMode: Int,
        mediaCodecSelector: MediaCodecSelector,
        enableDecoderFallback: Boolean,
        eventHandler: Handler,
        eventListener: VideoRendererEventListener,
        allowedVideoJoiningTimeMs: Long,
        out: ArrayList<Renderer>,
    ) {
        super.buildVideoRenderers(
            context, extensionRendererMode, mediaCodecSelector, enableDecoderFallback,
            eventHandler, eventListener, allowedVideoJoiningTimeMs, out,
        )
        // Same settings DefaultRenderersFactory gives its stock renderer (its Builder defaults match the
        // factory's); only the three overrides below differ, and only for Dolby Vision.
        val i = out.indexOfFirst { it.javaClass == MediaCodecVideoRenderer::class.java }
        if (i < 0) return
        val builder = MediaCodecVideoRenderer.Builder(context)
            .setCodecAdapterFactory(getCodecAdapterFactory())
            .setMediaCodecSelector(mediaCodecSelector)
            .setAllowedJoiningTimeMs(allowedVideoJoiningTimeMs)
            .setEnableDecoderFallback(enableDecoderFallback)
            .setEventHandler(eventHandler)
            .setEventListener(eventListener)
            .setMaxDroppedFramesToNotify(DefaultRenderersFactory.MAX_DROPPED_VIDEO_FRAME_COUNT_TO_NOTIFY)
        out[i] = DvAwareVideoRenderer(builder, policy)
    }
}

@OptIn(UnstableApi::class)
private class DvAwareVideoRenderer(
    builder: MediaCodecVideoRenderer.Builder,
    private val policy: DvPolicy,
) : MediaCodecVideoRenderer(builder) {
    override fun supportsFormat(mediaCodecSelector: MediaCodecSelector, format: Format): Int {
        if (policy.isBlocked(format)) return RendererCapabilities.create(C.FORMAT_UNSUPPORTED_SUBTYPE)
        return super.supportsFormat(mediaCodecSelector, policy.effective(format))
    }

    override fun getDecoderInfos(
        mediaCodecSelector: MediaCodecSelector,
        format: Format,
        requiresSecureDecoder: Boolean,
    ): MutableList<M3CodecInfo> {
        if (policy.isBlocked(format)) return ArrayList()
        return super.getDecoderInfos(mediaCodecSelector, policy.effective(format), requiresSecureDecoder)
    }

    override fun getMediaCodecConfiguration(
        codecInfo: M3CodecInfo,
        format: Format,
        crypto: MediaCrypto?,
        codecOperatingRate: Float,
    ): MediaCodecAdapter.Configuration =
        super.getMediaCodecConfiguration(codecInfo, policy.effective(format), crypto, codecOperatingRate)
}
