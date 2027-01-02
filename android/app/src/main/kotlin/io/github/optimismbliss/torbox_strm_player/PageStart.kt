package io.github.optimismbliss.torbox_strm_player

import android.content.Context
import android.net.Uri
import android.os.Build
import android.util.Log
import android.webkit.CookieManager
import androidx.annotation.OptIn
import androidx.webkit.Profile
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import androidx.webkit.WebViewOutcomeReceiver
import androidx.webkit.WebViewStartUpConfig
import androidx.webkit.WebViewStartUpResult
import androidx.webkit.WebViewStartupException
import java.net.InetAddress
import java.util.concurrent.Executors

/**
 * Brings the server's page up sooner (the Dart side is lib/screens/embedded_page.dart): the browser engine is loaded on
 * another thread, and the connection to the server opened, while Flutter still gets ready.
 */
object PageStart {
    private const val TAG = "PageStart"
    private const val POSTERS = 120L * 1024 * 1024
    private val worker = Executors.newCachedThreadPool()
    private var warmed = false
    private var used = false

    /** The server of a phone or tablet that browses; null on TVs, and before anything is set up. */
    private fun server(c: Context): String? {
        val p = c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        return if (p.getString("flutter.device_role", null) == "mobile") p.getString("flutter.server_url", null) else null
    }

    @Synchronized
    fun warmUp(context: Context) {
        // Android 7 and 8: the web view plugin has to see the first web view being made
        if (warmed || Build.VERSION.SDK_INT < 28) return
        warmed = true
        val c = context.applicationContext
        worker.execute {
            try {
                val page = server(c) ?: return@execute
                // the system remembers the answer, the browser asks for the same name in a moment
                worker.execute { runCatching { InetAddress.getAllByName(Uri.parse(page).host) } }
                val config = WebViewStartUpConfig.Builder(worker).build()
                WebViewCompat.startUpWebView(c, config, object : WebViewOutcomeReceiver<WebViewStartUpResult, WebViewStartupException> {
                    override fun onResult(result: WebViewStartUpResult) = connect(page)
                    override fun onError(error: WebViewStartupException) {
                        Log.w(TAG, "start-up: $error")
                    }
                })
            } catch (e: Throwable) {
                // no usable WebView on this device: the page says so when it opens
                Log.w(TAG, "warm-up: $e")
            }
        }
    }

    /** Recent versions of the web view only; the others connect when the page is asked for. */
    @OptIn(markerClass = [Profile.ExperimentalPreconnect::class, Profile.ExperimentalWarmUpRendererProcess::class])
    private fun connect(page: String) {
        try {
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) return
            val profile = ProfileStore.getInstance().getOrCreateProfile(Profile.DEFAULT_PROFILE_NAME)
            if (WebViewFeature.isFeatureSupported(WebViewFeature.PRECONNECT)) profile.preconnect(page)
            if (WebViewFeature.isFeatureSupported(WebViewFeature.WARM_UP_RENDERER_PROCESS)) profile.warmUpRendererProcess()
            // posters: the usual 20 MB hold a few hundred of them, after which they are fetched again and again
            if (WebViewFeature.isFeatureSupported(WebViewFeature.HTTP_CACHE_MANAGER)) {
                val cache = profile.httpCache
                if (cache.isUsingDefaultQuota && cache.defaultQuotaBytes < POSTERS) cache.setQuotaBytes(POSTERS)
            }
        } catch (e: Throwable) {
            Log.w(TAG, "connect: $e")
        }
    }

    /**
     * Whether the server knows this device as the app, by the cookie it gave it: then a page can be opened directly,
     * without the detour through `/app`.
     */
    fun known(page: String): Boolean {
        used = true
        return CookieManager.getInstance().getCookie(page).orEmpty().split(';').any { it.trim() == "tbs_app=1" }
    }

    /**
     * The app leaves the screen, after which the system may end it at any time. The browser writes cookies down half a
     * minute late: a login just made would be lost.
     */
    fun leave() {
        if (used) worker.execute { CookieManager.getInstance().flush() }
    }
}
