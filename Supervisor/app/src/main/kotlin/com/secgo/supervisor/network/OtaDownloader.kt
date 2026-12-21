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
    private const val MANIFEST_TOTAL_TIMEOUT_MS = 45_000L
    private const val DOWNLOAD_TOTAL_TIMEOUT_MS = 10 * 60_000L
    private const val MAX_MANIFEST_BYTES = 2L * 1024 * 1024
    private const val DEFAULT_MAX_DOWNLOAD_BYTES = 1536L * 1024 * 1024

    fun fetchManifest(manifestUrl: String, mirrorPrefix: String?): OtaManifest {
        val candidates = OtaPolicy.resolveCandidateUrls(listOf(manifestUrl), mirrorPrefix)
        val deadlineMs = System.currentTimeMillis() + MANIFEST_TOTAL_TIMEOUT_MS
        var lastError: Exception? = null
        for ((idx, url) in candidates.withIndex()) {
            if (System.currentTimeMillis() >= deadlineMs) {
                throw lastError ?: IOException("Manifest fetch exceeded overall timeout")
            }
            try {
                val body = httpGetString(url, deadlineMs)
                return OtaManifest.parse(body)
            } catch (e: Exception) {
                Log.w(TAG, "fetchManifest failed for $url: ${e.message}")
                lastError = e
                backoffBeforeNext(idx, candidates.size, deadlineMs)
            }
        }
        throw lastError ?: IOException("No valid manifest URL")
    }

    fun downloadFile(
        urls: List<String>,
        mirrorPrefix: String?,
        destination: File,
        maxBytes: Long = DEFAULT_MAX_DOWNLOAD_BYTES,
        onProgress: ((downloadedBytes: Long, totalBytes: Long) -> Unit)? = null,
    ): File {
        val candidates = OtaPolicy.resolveCandidateUrls(urls, mirrorPrefix)
        val deadlineMs = System.currentTimeMillis() + DOWNLOAD_TOTAL_TIMEOUT_MS
        var lastError: Exception? = null
        destination.parentFile?.mkdirs()

        for ((idx, url) in candidates.withIndex()) {
            if (System.currentTimeMillis() >= deadlineMs) {
                throw lastError ?: IOException("Download exceeded overall timeout")
            }
            val partFile = File(destination.parentFile, "${destination.name}.part")
            try {
                if (partFile.exists()) partFile.delete()
                httpDownloadToFile(url, partFile, deadlineMs, maxBytes, onProgress)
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
                backoffBeforeNext(idx, candidates.size, deadlineMs)
            }
        }
        throw lastError ?: IOException("Failed to download from all candidate URLs")
    }

    private fun backoffBeforeNext(currentIdx: Int, total: Int, deadlineMs: Long) {
        if (currentIdx + 1 >= total) return
        val remaining = deadlineMs - System.currentTimeMillis()
        if (remaining <= 500L) return
        val delayMs = ((currentIdx + 1) * 1000L).coerceAtMost(3_000L).coerceAtMost(remaining - 200L)
        if (delayMs > 0L) {
            try {
                Thread.sleep(delayMs)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
    }

    private fun httpGetString(urlStr: String, deadlineMs: Long): String {
        val conn = openConnectionWithRedirects(urlStr, deadlineMs)
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IOException("HTTP $code for $urlStr")
            }
            val out = java.io.ByteArrayOutputStream()
            val buf = ByteArray(16 * 1024)
            var total = 0L
            conn.inputStream.use { input ->
                while (true) {
                    if (System.currentTimeMillis() >= deadlineMs) {
                        throw IOException("Manifest read timed out for $urlStr")
                    }
                    val n = input.read(buf)
                    if (n <= 0) break
                    total += n
                    if (total > MAX_MANIFEST_BYTES) {
                        throw IOException("Manifest exceeds size limit ($MAX_MANIFEST_BYTES bytes)")
                    }
                    out.write(buf, 0, n)
                }
            }
            return out.toString(Charsets.UTF_8.name())
        } finally {
            conn.disconnect()
        }
    }

    private fun httpDownloadToFile(
        urlStr: String,
        target: File,
        deadlineMs: Long,
        maxBytes: Long,
        onProgress: ((Long, Long) -> Unit)?,
    ) {
        val conn = openConnectionWithRedirects(urlStr, deadlineMs)
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IOException("HTTP $code for $urlStr")
            }
            val total = conn.contentLengthLong
            if (maxBytes > 0L && total > maxBytes) {
                throw IOException("Content length $total exceeds limit $maxBytes")
            }
            var downloaded = 0L
            var lastReported = 0L
            conn.inputStream.use { input ->
                FileOutputStream(target).use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        if (System.currentTimeMillis() >= deadlineMs) {
                            throw IOException("Download timed out for $urlStr")
                        }
                        val n = input.read(buf)
                        if (n <= 0) break
                        downloaded += n
                        if (maxBytes > 0L && downloaded > maxBytes) {
                            throw IOException("Downloaded size exceeded limit $maxBytes")
                        }
                        output.write(buf, 0, n)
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

    private fun openConnectionWithRedirects(
        startUrl: String,
        deadlineMs: Long,
        maxRedirects: Int = 5,
    ): HttpURLConnection {
        var current = startUrl
        repeat(maxRedirects) {
            val remaining = (deadlineMs - System.currentTimeMillis()).toInt()
            if (remaining <= 0) throw IOException("Overall timeout exceeded before connecting")
            val conn = (URL(current).openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS.coerceAtMost(remaining)
                readTimeout = READ_TIMEOUT_MS.coerceAtMost(remaining)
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
