package com.secgo.supervisor.network

import android.util.Log
import com.secgo.supervisor.protocol.OtaManifest
import com.secgo.supervisor.protocol.OtaPolicy
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

object OtaDownloader {
    private const val TAG = "SecGoOtaDownloader"
    private const val CONNECT_TIMEOUT_MS = 15_000
    private const val READ_TIMEOUT_MS = 30_000

    fun fetchManifest(manifestUrl: String, mirrorPrefix: String?): OtaManifest {
        val candidates = OtaPolicy.resolveCandidateUrls(listOf(manifestUrl), mirrorPrefix)
        var lastError: Exception? = null
        for (url in candidates) {
            try {
                val body = httpGetString(url)
                return OtaManifest.parse(body)
            } catch (e: Exception) {
                Log.w(TAG, "fetchManifest failed for $url: ${e.message}")
                lastError = e
            }
        }
        throw lastError ?: IOException("No valid manifest URL")
    }

    fun downloadFile(
        urls: List<String>,
        mirrorPrefix: String?,
        destination: File,
        onProgress: ((downloadedBytes: Long, totalBytes: Long) -> Unit)? = null,
    ): File {
        val candidates = OtaPolicy.resolveCandidateUrls(urls, mirrorPrefix)
        var lastError: Exception? = null
        destination.parentFile?.mkdirs()

        for (url in candidates) {
            val partFile = File(destination.parentFile, "${destination.name}.part")
            try {
                if (partFile.exists()) partFile.delete()
                httpDownloadToFile(url, partFile, onProgress)
                if (destination.exists()) destination.delete()
                if (!partFile.renameTo(destination)) {
                    partFile.copyTo(destination, overwrite = true)
                    partFile.delete()
                }
                return destination
            } catch (e: Exception) {
                Log.w(TAG, "downloadFile failed for $url: ${e.message}")
                partFile.delete()
                lastError = e
            }
        }
        throw lastError ?: IOException("Failed to download from all candidate URLs")
    }

    private fun httpGetString(urlStr: String): String {
        val conn = openConnectionWithRedirects(urlStr)
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IOException("HTTP $code for $urlStr")
            }
            return conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
        } finally {
            conn.disconnect()
        }
    }

    private fun httpDownloadToFile(
        urlStr: String,
        target: File,
        onProgress: ((Long, Long) -> Unit)?,
    ) {
        val conn = openConnectionWithRedirects(urlStr)
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IOException("HTTP $code for $urlStr")
            }
            val total = conn.contentLengthLong
            var downloaded = 0L
            var lastReported = 0L
            conn.inputStream.use { input ->
                FileOutputStream(target).use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        output.write(buf, 0, n)
                        downloaded += n
                        if (onProgress != null && (downloaded - lastReported >= 256 * 1024 || downloaded == total)) {
                            lastReported = downloaded
                            onProgress(downloaded, total)
                        }
                    }
                    output.fd.sync()
                }
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun openConnectionWithRedirects(startUrl: String, maxRedirects: Int = 5): HttpURLConnection {
        var current = startUrl
        repeat(maxRedirects) {
            val conn = (URL(current).openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                requestMethod = "GET"
                setRequestProperty("User-Agent", "SecGoSupervisor/1.0")
            }
            val code = conn.responseCode
            if (code == HttpURLConnection.HTTP_MOVED_PERM ||
                code == HttpURLConnection.HTTP_MOVED_TEMP ||
                code == HttpURLConnection.HTTP_SEE_OTHER ||
                code == 307 ||
                code == 308
            ) {
                val loc = conn.getHeaderField("Location")
                conn.disconnect()
                if (loc.isNullOrBlank()) throw IOException("Redirect without Location header")
                current = URL(URL(current), loc).toString()
            } else {
                return conn
            }
        }
        throw IOException("Too many redirects for $startUrl")
    }
}
