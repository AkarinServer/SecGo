package com.secgo.supervisor.security

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.os.Build
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest

data class ApkVerificationResult(
    val ok: Boolean,
    val packageName: String? = null,
    val versionCode: Long = -1L,
    val versionName: String? = null,
    val sha256: String? = null,
    val error: String? = null,
)

object PackageVerifier {
    fun computeSha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buf)
                if (read <= 0) break
                digest.update(buf, 0, read)
            }
        }
        return digest.digest().toHex()
    }

    fun verifySha256(file: File, expectedSha256: String): Boolean {
        val normalized = expectedSha256.trim().lowercase()
        if (normalized.length != 64) return false
        if (!file.exists() || !file.isFile) return false
        return computeSha256(file).equals(normalized, ignoreCase = true)
    }

    fun verifyApk(
        context: Context,
        apkFile: File,
        expectedPackageName: String,
        expectedSha256: String? = null,
        requireMatchingSignature: Boolean = true,
    ): ApkVerificationResult {
        if (!apkFile.exists() || !apkFile.isFile || apkFile.length() == 0L) {
            return ApkVerificationResult(ok = false, error = "APK file missing or empty")
        }

        val actualSha256 = computeSha256(apkFile)
        if (!expectedSha256.isNullOrBlank() &&
            !actualSha256.equals(expectedSha256.trim(), ignoreCase = true)
        ) {
            return ApkVerificationResult(
                ok = false,
                sha256 = actualSha256,
                error = "SHA-256 mismatch: expected=$expectedSha256 actual=$actualSha256",
            )
        }

        val pm = context.packageManager
        val archiveInfo = getPackageArchiveInfoCompat(pm, apkFile.absolutePath)
            ?: return ApkVerificationResult(
                ok = false,
                sha256 = actualSha256,
                error = "Failed to parse APK archive",
            )

        if (archiveInfo.packageName != expectedPackageName) {
            return ApkVerificationResult(
                ok = false,
                packageName = archiveInfo.packageName,
                sha256 = actualSha256,
                error = "Unexpected packageName=${archiveInfo.packageName}, expected=$expectedPackageName",
            )
        }

        val archiveSigners = extractSignerDigests(archiveInfo)
        if (archiveSigners.isEmpty()) {
            return ApkVerificationResult(
                ok = false,
                packageName = archiveInfo.packageName,
                sha256 = actualSha256,
                error = "APK has no signing certificates",
            )
        }

        if (requireMatchingSignature) {
            // Trust signatures matching either the currently installed target package OR Supervisor itself.
            val trustedSigners = LinkedHashSet<String>()
            getInstalledPackageInfoCompat(pm, expectedPackageName)?.let {
                trustedSigners.addAll(extractSignerDigests(it))
            }
            getInstalledPackageInfoCompat(pm, context.packageName)?.let {
                trustedSigners.addAll(extractSignerDigests(it))
            }
            if (trustedSigners.isNotEmpty() && archiveSigners.none { it in trustedSigners }) {
                return ApkVerificationResult(
                    ok = false,
                    packageName = archiveInfo.packageName,
                    sha256 = actualSha256,
                    error = "APK signature does not match installed trusted certificates",
                )
            }
        }

        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            archiveInfo.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            archiveInfo.versionCode.toLong()
        }

        return ApkVerificationResult(
            ok = true,
            packageName = archiveInfo.packageName,
            versionCode = versionCode,
            versionName = archiveInfo.versionName,
            sha256 = actualSha256,
        )
    }

    fun getInstalledVersionCode(context: Context, packageName: String): Long {
        val info = getInstalledPackageInfoCompat(context.packageManager, packageName) ?: return -1L
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
    }

    fun getInstalledVersionName(context: Context, packageName: String): String {
        return getInstalledPackageInfoCompat(context.packageManager, packageName)?.versionName ?: ""
    }

    fun getInstalledApkPath(context: Context, packageName: String): String? {
        return try {
            context.packageManager.getApplicationInfo(packageName, 0).sourceDir
        } catch (_: Exception) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun getPackageArchiveInfoCompat(pm: PackageManager, path: String): PackageInfo? {
        // Android 9/10 (API 28-29) AOSP bug: ApplicationPackageManager.getPackageArchiveInfo only
        // triggers PackageParser.collectCertificates() when GET_SIGNATURES is set alongside
        // GET_SIGNING_CERTIFICATES. Passing both guarantees signing certificates are populated.
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES
        } else {
            PackageManager.GET_SIGNATURES
        }
        return pm.getPackageArchiveInfo(path, flags)
    }

    @Suppress("DEPRECATION")
    private fun getInstalledPackageInfoCompat(pm: PackageManager, packageName: String): PackageInfo? {
        return try {
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES
            } else {
                PackageManager.GET_SIGNATURES
            }
            pm.getPackageInfo(packageName, flags)
        } catch (_: Exception) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun extractSignerDigests(info: PackageInfo): Set<String> {
        val sigs: Array<Signature>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.let { si ->
                val primary = if (si.hasMultipleSigners()) {
                    si.apkContentsSigners
                } else {
                    si.signingCertificateHistory ?: si.apkContentsSigners
                }
                if (primary != null && primary.isNotEmpty()) primary else null
            } ?: info.signatures
        } else {
            info.signatures
        }
        if (sigs == null || sigs.isEmpty()) return emptySet()
        return sigs.map { sig ->
            val md = MessageDigest.getInstance("SHA-256")
            md.digest(sig.toByteArray()).toHex()
        }.toSet()
    }

    private fun ByteArray.toHex(): String {
        val sb = StringBuilder(size * 2)
        for (b in this) {
            sb.append(String.format("%02x", b))
        }
        return sb.toString()
    }
}
