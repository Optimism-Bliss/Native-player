package io.github.optimismbliss.torbox_strm_player

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.net.http.SslError
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.util.Log
import android.view.KeyEvent
import android.webkit.ClientCertRequest
import android.webkit.CookieManager
import android.webkit.HttpAuthHandler
import android.webkit.RenderProcessGoneDetail
import android.webkit.SafeBrowsingResponse
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.annotation.OptIn
import androidx.annotation.RequiresApi
import androidx.webkit.Profile
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import androidx.webkit.WebViewOutcomeReceiver
import androidx.webkit.WebViewStartUpConfig
import androidx.webkit.WebViewStartUpResult
import androidx.webkit.WebViewStartupException
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.Future

/**
 * Brings the server's page up sooner (the Dart side is lib/screens/embedded_page.dart).
 *
 * [warmUp], as the activity starts: the browser engine is loaded on another thread and the connection to the server is
 * opened while Flutter still gets ready. [use], just before the first load: the page's HTML, which is the same for
 * everybody and changes only with the server's version, comes from the copy kept last time; the server is asked for a
 * newer one at the same moment and the page is loaded again when there is one.
 */
object PageStart {
    private const val TAG = "PageStart"
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newCachedThreadPool()
    private var warmed = false
    @Volatile private var copy: Future<Kept?>? = null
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
                copy = worker.submit<Kept?> { Kept.read(c, page) }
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

    @OptIn(markerClass = [Profile.ExperimentalPreconnect::class, Profile.ExperimentalWarmUpRendererProcess::class])
    private fun connect(page: String) {
        try {
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) return
            val profile = ProfileStore.getInstance().getOrCreateProfile(Profile.DEFAULT_PROFILE_NAME)
            if (WebViewFeature.isFeatureSupported(WebViewFeature.PRECONNECT)) profile.preconnect(page)
            if (WebViewFeature.isFeatureSupported(WebViewFeature.WARM_UP_RENDERER_PROCESS)) profile.warmUpRendererProcess()
        } catch (e: Throwable) {
            Log.w(TAG, "connect: $e")
        }
    }

    /**
     * [view] is set up and opens a page of the server at [page] next. Answers whether the server knows this device as the
     * app (its cookie is there, so that `/app` can be skipped). [outdated] is called when what is shown turns out to be an
     * old copy, or the server cannot be reached: the page has to be loaded again, from the server.
     */
    fun use(context: Context, view: WebView, page: String, outdated: () -> Unit): Boolean {
        used = true
        val c = context.applicationContext
        val cookie = cookies(page)
        val known = cookie.split(';').any { it.trim() == "tbs_app=1" }
        if (Build.VERSION.SDK_INT < 26) return known
        val kept = if (known) kept(c, page) else null
        val agent = view.settings.userAgentString
        view.webViewClient = Client(view.webViewClient, Uri.parse(page), kept) {
            worker.execute { if (!refresh(c, page, kept, cookie, agent)) main.post(outdated) }
        }
        // nothing kept yet: fetched for the next start once this one is over
        if (kept == null) {
            main.postDelayed({
                val now = cookies(page)
                worker.execute { refresh(c, page, null, now, agent) }
            }, 8_000)
        }
        return known
    }

    private fun cookies(page: String) = CookieManager.getInstance().getCookie(page).orEmpty()

    /**
     * The app leaves the screen, after which the system may end it at any time. Cookies are written by the browser half a
     * minute late: a login just made would be lost.
     */
    fun leave() {
        if (used) worker.execute { CookieManager.getInstance().flush() }
    }

    /** Read by [warmUp] already, unless this is another server or another screen. */
    private fun kept(c: Context, page: String): Kept? {
        val read = copy ?: worker.submit<Kept?> { Kept.read(c, page) }
        copy = null
        return try {
            read.get()?.takeIf { it.page == page }
        } catch (e: Exception) {
            null
        }
    }

    /** Asks the server for the page. True when [kept] is what it has. */
    private fun refresh(c: Context, page: String, kept: Kept?, cookie: String, agent: String): Boolean {
        val http = URL(page).openConnection() as HttpURLConnection
        try {
            http.connectTimeout = 10_000
            http.readTimeout = 15_000
            http.instanceFollowRedirects = false
            http.setRequestProperty("Cookie", cookie)
            http.setRequestProperty("User-Agent", agent)
            http.setRequestProperty("Accept", "text/html")
            if (kept != null) http.setRequestProperty("If-None-Match", kept.tag)
            val status = http.responseCode
            if (status == 304) return true
            val tag = http.getHeaderField("ETag")
            if (status != 200 || tag == null || !http.contentType.orEmpty().startsWith("text/html")) {
                // signed out, or not a page to keep: the page itself leads to where it has to go
                Kept.forget(c)
                return true
            }
            val body = http.inputStream.use { it.readBytes() }
            val headers = JSONObject()
            for ((name, values) in http.headerFields) {
                if (name != null && name.lowercase() !in Kept.notKept) headers.put(name, values.joinToString(", "))
            }
            Kept.write(c, page, tag, headers, body)
            return tag == kept?.tag
        } catch (e: IOException) {
            Log.w(TAG, "refresh: ${e.javaClass.simpleName}")
            return false
        } finally {
            http.disconnect()
        }
    }

    /** The page's HTML with its headers, as the server sent it last time. */
    private class Kept(val page: String, val tag: String, private val headers: Map<String, String>, private val body: ByteArray) {
        fun answer() = WebResourceResponse("text/html", "utf-8", 200, "OK", headers, ByteArrayInputStream(body))

        companion object {
            /** What belongs to one connection or one answer, not to the page. */
            val notKept = setOf(
                "set-cookie", "content-encoding", "content-length", "content-type", "transfer-encoding", "connection",
                "keep-alive", "date", "vary", "x-android-sent-millis", "x-android-received-millis",
                "x-android-response-source", "x-android-selected-protocol",
            )

            private fun file(c: Context) = File(c.noBackupFilesDir, "page")

            /** One file, so that headers and text always belong together: a line of JSON, then the text. */
            fun read(c: Context, page: String): Kept? = try {
                val all = file(c).readBytes()
                val end = all.indexOf('\n'.code.toByte())
                val head = JSONObject(String(all, 0, end))
                if (head.getString("page") != page) {
                    null
                } else {
                    val h = head.getJSONObject("headers")
                    Kept(page, head.getString("tag"), h.keys().asSequence().associateWith { h.getString(it) }, all.copyOfRange(end + 1, all.size))
                }
            } catch (e: Exception) {
                null
            }

            fun write(c: Context, page: String, tag: String, headers: JSONObject, body: ByteArray) {
                val head = JSONObject().put("page", page).put("tag", tag).put("headers", headers).toString()
                val next = File(c.noBackupFilesDir, "page.new")
                next.outputStream().use {
                    it.write(head.toByteArray())
                    it.write('\n'.code)
                    it.write(body)
                }
                next.renameTo(file(c))
            }

            fun forget(c: Context) {
                file(c).delete()
            }
        }
    }

    /** Signed out or another server: the next start asks the server first. */
    fun forget(c: Context) = worker.execute { Kept.forget(c.applicationContext) }

    /**
     * The web view's own client with two differences: the first request for the page is answered with [kept] ([used] is
     * called then), and the app is not told of every single file a page loads, which nobody listens to.
     */
    @RequiresApi(26)
    private class Client(
        private val inner: WebViewClient,
        private val page: Uri,
        @Volatile private var kept: Kept?,
        private val used: () -> Unit,
    ) : WebViewClient() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val copy = kept
            if (copy != null && request.isForMainFrame) {
                // only once: a reload, or the same page later, goes to the server
                kept = null
                val u = request.url
                if (request.method == "GET" && u.scheme == page.scheme && u.authority == page.authority && u.path == page.path) {
                    used()
                    return copy.answer()
                }
            }
            return inner.shouldInterceptRequest(view, request)
        }

        override fun onLoadResource(view: WebView, url: String) {}

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = inner.shouldOverrideUrlLoading(view, request)
        override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) = inner.onPageStarted(view, url, favicon)
        override fun onPageFinished(view: WebView, url: String) = inner.onPageFinished(view, url)
        override fun onPageCommitVisible(view: WebView, url: String) = inner.onPageCommitVisible(view, url)
        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) =
            inner.onReceivedError(view, request, error)
        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) =
            inner.onReceivedHttpError(view, request, response)
        override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) =
            inner.onReceivedSslError(view, handler, error)
        override fun onReceivedClientCertRequest(view: WebView, request: ClientCertRequest) =
            inner.onReceivedClientCertRequest(view, request)
        override fun onReceivedHttpAuthRequest(view: WebView, handler: HttpAuthHandler, host: String, realm: String) =
            inner.onReceivedHttpAuthRequest(view, handler, host, realm)
        override fun onReceivedLoginRequest(view: WebView, realm: String, account: String?, args: String) =
            inner.onReceivedLoginRequest(view, realm, account, args)
        override fun onFormResubmission(view: WebView, dontResend: Message, resend: Message) =
            inner.onFormResubmission(view, dontResend, resend)
        override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) =
            inner.doUpdateVisitedHistory(view, url, isReload)
        override fun shouldOverrideKeyEvent(view: WebView, event: KeyEvent) = inner.shouldOverrideKeyEvent(view, event)
        override fun onUnhandledKeyEvent(view: WebView, event: KeyEvent) = inner.onUnhandledKeyEvent(view, event)
        override fun onScaleChanged(view: WebView, oldScale: Float, newScale: Float) = inner.onScaleChanged(view, oldScale, newScale)
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail) = inner.onRenderProcessGone(view, detail)

        @RequiresApi(27)
        override fun onSafeBrowsingHit(view: WebView, request: WebResourceRequest, threatType: Int, callback: SafeBrowsingResponse) =
            inner.onSafeBrowsingHit(view, request, threatType, callback)
    }
}
