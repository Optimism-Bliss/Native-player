package io.github.optimismbliss.torbox_strm_player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

/**
 * "Báo tập mới": asks the server for new episodes of the shows being followed every few hours, also while the app is
 * closed, and shows a notification for each show. Where to ask comes from lib/news/episode_news.dart.
 */
object EpisodeNews {
    private const val JOB = 4711
    private const val CHANNEL = "episodes"
    private const val TAG = "EpisodeNews"
    private const val HOUR = 3_600_000L

    private fun prefs(c: Context): SharedPreferences = c.getSharedPreferences("episode_news", Context.MODE_PRIVATE)

    fun handle(c: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> start(c, call.argument<String>("url") ?: "", call.argument<String>("token") ?: "")
            "stop" -> stop(c)
            "forget" -> {
                stop(c)
                prefs(c).edit().clear().apply()
            }
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    private fun start(c: Context, url: String, token: String) {
        if (url.isEmpty() || token.isEmpty()) return
        val p = prefs(c)
        val edit = p.edit().putString("url", url).putString("token", token).putBoolean("refused", false)
        // nothing from before it was turned on
        if (p.getLong("since", 0) == 0L) edit.putLong("since", System.currentTimeMillis() / 1000)
        edit.apply()
        if (Build.VERSION.SDK_INT >= 26) {
            manager(c).createNotificationChannel(NotificationChannel(CHANNEL, "Tập mới", NotificationManager.IMPORTANCE_DEFAULT))
        }
        val jobs = c.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
        // asking for it again would start the wait over
        if (jobs.allPendingJobs.any { it.id == JOB }) return
        val job = JobInfo.Builder(JOB, ComponentName(c, EpisodeNewsJob::class.java))
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            .setPeriodic(3 * HOUR)
            .setPersisted(true)
        jobs.schedule(job.build())
    }

    private fun stop(c: Context) {
        (c.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler).cancel(JOB)
        // turned on again later: nothing from the time in between
        prefs(c).edit().remove("since").apply()
    }

    private fun manager(c: Context) = c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    /** Returns false when it should be tried again soon. */
    fun check(c: Context): Boolean {
        val p = prefs(c)
        val url = p.getString("url", null) ?: return true
        val token = p.getString("token", null) ?: return true
        if (p.getBoolean("refused", false)) return true
        val since = p.getLong("since", 0)
        if (since == 0L) return true
        val http = URL("$url?since=$since").openConnection() as HttpURLConnection
        try {
            http.connectTimeout = 15_000
            http.readTimeout = 30_000
            http.instanceFollowRedirects = false
            http.setRequestProperty("X-Watch-Token", token)
            val status = http.responseCode
            if (status != 200) {
                Log.w(TAG, "HTTP $status")
                // signed out elsewhere or not opened for a month: the page brings a new token
                if (status == 401) p.edit().putBoolean("refused", true).apply()
                return status < 500
            }
            val answer = JSONObject(http.inputStream.bufferedReader().readText())
            // turned off, or somebody else signed in, while the server was thinking
            if (p.getString("token", null) != token || p.getLong("since", 0) != since) return true
            show(c, p, answer.getJSONArray("items"))
            p.edit().putLong("since", answer.getLong("now")).apply()
            return true
        } catch (e: Exception) {
            Log.w(TAG, "check: $e")
            return false
        } finally {
            http.disconnect()
        }
    }

    private fun show(c: Context, p: SharedPreferences, items: JSONArray) {
        val told = JSONObject(p.getString("told", null) ?: "{}")
        for (i in 0 until items.length()) {
            val item = items.getJSONObject(i)
            val show = item.getString("show")
            val last = item.getJSONArray("last")
            // files that moved come as new ones
            val number = last.getLong(0) * 100_000 + last.getLong(1)
            if (told.optLong(show, 0) >= number) continue
            told.put(show, number)
            notify(c, show, item.getString("title"), text(item), poster(item.optString("poster")))
        }
        p.edit().putString("told", told.toString()).apply()
    }

    private fun text(item: JSONObject): String {
        val first = item.getJSONArray("first")
        val last = item.getJSONArray("last")
        val season = last.getInt(0)
        val name = if (season > 1) "Mùa $season tập ${last.getInt(1)}" else "Tập ${last.getInt(1)}"
        val count = item.getInt("count")
        return when {
            count <= 1 -> "$name đã có để xem"
            first.getInt(0) == season && last.getInt(1) - first.getInt(1) == count - 1 ->
                (if (season > 1) "Mùa $season tập " else "Tập ") + "${first.getInt(1)}–${last.getInt(1)} đã có để xem"
            else -> "$count tập mới, mới nhất: ${name.replaceFirstChar { it.lowercase() }}"
        }
    }

    private fun poster(path: String): Bitmap? {
        if (!Regex("^/[\\w-]+\\.(jpg|jpeg|png|webp)$").matches(path)) return null
        return try {
            val http = URL("https://image.tmdb.org/t/p/w185$path").openConnection() as HttpURLConnection
            http.connectTimeout = 10_000
            http.readTimeout = 15_000
            http.inputStream.use { BitmapFactory.decodeStream(it) }
        } catch (e: Exception) {
            null
        }
    }

    private fun notify(c: Context, show: String, title: String, text: String, poster: Bitmap?) {
        val link = Uri.Builder().scheme("torboxstrm").authority("show").appendQueryParameter("g", show).build()
        val open = PendingIntent.getActivity(
            c, show.hashCode(),
            Intent(Intent.ACTION_VIEW, link, c, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        @Suppress("DEPRECATION")
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(c, CHANNEL) else Notification.Builder(c)
        b.setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setAutoCancel(true)
            .setContentIntent(open)
        if (poster != null) b.setLargeIcon(poster)
        manager(c).notify(show, JOB, b.build())
    }
}

class EpisodeNewsJob : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        thread {
            val done = EpisodeNews.check(applicationContext)
            jobFinished(params, !done)
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean = true
}
