package io.github.optimismbliss.torbox_strm_player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The film mpv plays in the controls of the system: lock screen, notification, headphone buttons, watch, car (channel
 * `torboxstrm/controls`). lib/player/media_controls.dart says what to show and does what is pressed.
 */
class MediaControls(private val context: Context, private val channel: MethodChannel) : MethodChannel.MethodCallHandler {
    private val main = Handler(Looper.getMainLooper())
    private var session: MediaSession? = null
    private var film: Map<*, *> = emptyMap<Any, Any>()
    private var poster: Bitmap? = null

    /** Stopped for so long that nobody comes back to it from the lock screen; the next play shows it again. */
    private val expire = Runnable { hide() }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "show" -> show(call.arguments as Map<*, *>)
            "poster" -> {
                poster = (call.arguments as? ByteArray)?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
                if (session != null) update()
            }
            "hide" -> hide()
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    private fun flag(name: String) = film[name] == true
    private fun number(name: String) = (film[name] as? Number)?.toLong() ?: 0L

    private fun show(now: Map<*, *>) {
        val was = flag("playing")
        film = now
        if (session == null) {
            // a film that was stopped long ago says something new (its length, a jump): still nothing to show
            if (!flag("playing")) return
            session = MediaSession(context, "TorBoxSTRM").apply {
                setCallback(pressed, main)
                context.packageManager.getLaunchIntentForPackage(context.packageName)?.let { setSessionActivity(openApp(it)) }
                isActive = true
            }
        }
        if (flag("playing")) main.removeCallbacks(expire) else if (was) main.postDelayed(expire, 30 * 60_000L)
        update()
    }

    fun hide() {
        main.removeCallbacks(expire)
        session?.release()
        session = null
        PlayService.hide(context)
    }

    private fun tell(event: String, args: Any? = null) = channel.invokeMethod(event, args)

    private val pressed = object : MediaSession.Callback() {
        override fun onPlay() = tell("play")
        override fun onPause() = tell("pause")
        override fun onStop() = tell("pause")
        override fun onSkipToNext() = tell("next")
        override fun onSkipToPrevious() = tell("previous")
        override fun onRewind() = tell("back")
        override fun onFastForward() = tell("forward")
        override fun onSeekTo(pos: Long) = tell("seek", mapOf("ms" to pos))
        override fun onCustomAction(action: String, extras: Bundle?) = tell(action)
    }

    private fun openApp(launch: Intent) = PendingIntent.getActivity(
        context, 1, launch.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun update() {
        val s = session ?: return
        s.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, film["title"] as? String)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, film["show"] as? String)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, number("duration").let { if (it > 0) it else -1 })
                .apply { poster?.let { putBitmap(MediaMetadata.METADATA_KEY_ART, it) } }
                .build()
        )
        val playing = flag("playing")
        var can = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SEEK_TO or PlaybackState.ACTION_REWIND or PlaybackState.ACTION_FAST_FORWARD
        if (flag("next")) can = can or PlaybackState.ACTION_SKIP_TO_NEXT
        if (flag("previous")) can = can or PlaybackState.ACTION_SKIP_TO_PREVIOUS
        s.setPlaybackState(
            PlaybackState.Builder()
                .setActions(can)
                .setState(
                    when {
                        !playing -> PlaybackState.STATE_PAUSED
                        flag("buffering") -> PlaybackState.STATE_BUFFERING
                        else -> PlaybackState.STATE_PLAYING
                    },
                    number("position"),
                    if (playing && !flag("buffering")) (film["rate"] as? Number)?.toFloat() ?: 1f else 0f,
                )
                // Android 13+ draws its buttons from here
                .addCustomAction("back", "Lùi ${number("back")} giây", android.R.drawable.ic_media_rew)
                .addCustomAction("forward", "Tới ${number("forward")} giây", android.R.drawable.ic_media_ff)
                .build()
        )
        PlayService.show(context, notification(s, playing), playing)
    }

    private fun notification(s: MediaSession, playing: Boolean): Notification {
        val b = PlayService.builder(context)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(film["title"] as? String)
            .setContentText(film["show"] as? String)
            .setLargeIcon(poster)
            .setContentIntent(s.controller.sessionActivity)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setShowWhen(false)
            .setOngoing(playing)
        // Android 12 and older draw these
        val shown = mutableListOf<Int>()
        fun button(event: String, icon: Int, title: String, small: Boolean = false) {
            if (small) shown.add(count)
            count++
            val i = Intent(context, PlayService::class.java).setAction(event)
            val p = PendingIntent.getService(context, 0, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            b.addAction(Notification.Action.Builder(Icon.createWithResource(context, icon), title, p).build())
        }
        count = 0
        if (flag("previous")) button("previous", android.R.drawable.ic_media_previous, "Tập trước")
        button("back", android.R.drawable.ic_media_rew, "Lùi ${number("back")} giây", small = true)
        if (playing) button("pause", android.R.drawable.ic_media_pause, "Dừng", small = true)
        else button("play", android.R.drawable.ic_media_play, "Phát", small = true)
        button("forward", android.R.drawable.ic_media_ff, "Tới ${number("forward")} giây", small = true)
        if (flag("next")) button("next", android.R.drawable.ic_media_next, "Tập sau")
        return b.setStyle(
            Notification.MediaStyle().setMediaSession(s.sessionToken).setShowActionsInCompactView(*shown.toIntArray())
        ).build()
    }

    private var count = 0

    /** A button of the notification. */
    fun press(event: String) = tell(event)
}

/**
 * Keeps the app alive while its film plays or waits on the lock screen: without it Android takes away the network, then
 * the app. Shows the notification [MediaControls] made.
 */
class PlayService : Service() {
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        intent?.action?.let { controls?.press(it) }
        front()
        return START_NOT_STICKY
    }

    private fun front() {
        // Android insists on a notification even from a service that has nothing left to do
        val n = shown ?: builder(this).setSmallIcon(android.R.drawable.ic_media_play).build()
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else {
                startForeground(ID, n)
            }
        } catch (e: Exception) {
            Log.w("PlayService", "foreground: $e")
        }
        if (shown == null) return stopSelf()
        if (playing) hold() else letGo()
    }

    /** Sound with the screen off: the processor and Wi-Fi must not go to sleep. */
    private fun hold() {
        if (wake != null) return
        wake = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "torboxstrm:play")
            .apply { setReferenceCounted(false); acquire(6 * 60 * 60 * 1000L) }
        @Suppress("DEPRECATION")
        wifi = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "torboxstrm:play")
            .apply { setReferenceCounted(false); acquire() }
    }

    private fun letGo() {
        wake?.let { if (it.isHeld) it.release() }
        wifi?.let { if (it.isHeld) it.release() }
        wake = null
        wifi = null
    }

    /** The app was swiped away. */
    override fun onTaskRemoved(rootIntent: Intent?) = stopSelf()

    override fun onDestroy() {
        if (running === this) running = null
        letGo()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "play"
        private const val ID = 4208
        private var running: PlayService? = null
        private var shown: Notification? = null
        private var playing = false

        /** Set while the app's screen lives. */
        var controls: MediaControls? = null

        fun builder(context: Context): Notification.Builder {
            if (Build.VERSION.SDK_INT < 26) {
                @Suppress("DEPRECATION")
                return Notification.Builder(context)
            }
            (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).createNotificationChannel(
                NotificationChannel(CHANNEL, "Đang phát", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) }
            )
            return Notification.Builder(context, CHANNEL)
        }

        fun show(context: Context, notification: Notification, playing: Boolean) {
            shown = notification
            this.playing = playing
            running?.let { return it.front() }
            val i = Intent(context, PlayService::class.java)
            try {
                context.startService(i)
            } catch (e: IllegalStateException) {
                // the app is off the screen; allowed right after a press on the lock screen
                try {
                    if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(i)
                } catch (e2: Exception) {
                    Log.w("PlayService", "start: $e2")
                }
            }
        }

        fun hide(context: Context) {
            shown = null
            playing = false
            // not running yet although asked for: it finds nothing to show and stops by itself
            running?.let {
                it.letGo()
                it.stopSelf()
            }
        }
    }
}
