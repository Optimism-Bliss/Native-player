package io.github.optimismbliss.torbox_strm_player

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Sound shared with the other apps while mpv plays (channel `torboxstrm/sound`; lib/player/sound_focus.dart decides what
 * happens to the film): calls, another app that starts playing, headphones pulled out. Media3 does this by itself.
 */
class SoundFocus(private val context: Context, private val channel: MethodChannel) : MethodChannel.MethodCallHandler {
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var held = false
    private var listening = false

    private val onFocus = AudioManager.OnAudioFocusChangeListener { change ->
        held = change == AudioManager.AUDIOFOCUS_GAIN
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS -> tell("lost")
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> tell("interrupted")
            AudioManager.AUDIOFOCUS_GAIN -> tell("back")
            // Android lowers the volume by itself for a moment
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> held = true
        }
    }

    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) = tell("noisy")
    }

    // Android 8+
    private val request by lazy {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build()
            )
            .setOnAudioFocusChangeListener(onFocus, Handler(Looper.getMainLooper()))
            .build()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "take" -> result.success(take())
            "give" -> { give(); result.success(null) }
            else -> result.notImplemented()
        }
    }

    /// False while something more important has the sound: a call.
    private fun take(): Boolean {
        if (!listening) {
            listening = true
            context.registerReceiver(noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        }
        if (held) return true
        val answer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audio.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            audio.requestAudioFocus(onFocus, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        }
        held = answer == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return held
    }

    fun give() {
        if (!listening) return
        listening = false
        held = false
        context.unregisterReceiver(noisy)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audio.abandonAudioFocusRequest(request)
        } else {
            @Suppress("DEPRECATION")
            audio.abandonAudioFocus(onFocus)
        }
    }

    private fun tell(event: String) = channel.invokeMethod(event, null)
}
