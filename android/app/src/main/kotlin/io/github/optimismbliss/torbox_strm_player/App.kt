package io.github.optimismbliss.torbox_strm_player

import android.app.ActivityManager
import android.app.Application
import com.alexmercerind.media_kit_libs_android_video.MediaKitLibsAndroidVideoPlugin
import io.flutter.FlutterInjector
import kotlin.concurrent.thread

/** Starts what takes long on other threads as soon as the process is there, while the system still gets the activity ready. */
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        // started for somebody to look at; not for the job that asks for new episodes (EpisodeNews.kt)
        val state = ActivityManager.RunningAppProcessInfo().also { ActivityManager.getMyMemoryState(it) }
        if (state.importance != ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND) return
        FlutterInjector.instance().flutterLoader().startInitialization(this)
        thread {
            // The first object of this class loads libmpv (19 MB); Flutter makes one in a moment, on the main thread.
            // One after the other: libraries are loaded one at a time, and the main thread waits for Flutter's.
            MediaKitLibsAndroidVideoPlugin()
            PageStart.warmUp(this)
        }
    }
}
