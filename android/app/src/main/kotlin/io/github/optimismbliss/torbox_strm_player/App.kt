package io.github.optimismbliss.torbox_strm_player

import android.app.ActivityManager
import android.app.Application
import io.flutter.FlutterInjector

/** Starts what takes long on other threads as soon as the process is there, while the system still gets the activity ready. */
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        // started for somebody to look at; not for the job that asks for new episodes (EpisodeNews.kt)
        val state = ActivityManager.RunningAppProcessInfo().also { ActivityManager.getMyMemoryState(it) }
        if (state.importance != ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND) return
        FlutterInjector.instance().flutterLoader().startInitialization(this)
        PageStart.warmUp(this)
    }
}
