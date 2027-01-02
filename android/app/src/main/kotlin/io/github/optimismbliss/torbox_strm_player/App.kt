package io.github.optimismbliss.torbox_strm_player

import android.app.ActivityManager
import android.app.Application
import com.alexmercerind.media_kit_libs_android_video.MediaKitLibsAndroidVideoPlugin
import com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper
import com.github.dart_lang.jni.JniPlugin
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
            // Each of these classes loads a library when it is first touched, libmpv (19 MB) among them, and Flutter
            // touches them in a moment on the main thread. Libraries are loaded one at a time: the big ones of the
            // browser engine come after them, or the main thread would wait for those too.
            runCatching {
                JniPlugin()
                MediaKitLibsAndroidVideoPlugin()
                MediaKitAndroidHelper.setApplicationContextJava(this)
            }
            PageStart.warmUp(this)
        }
    }
}
