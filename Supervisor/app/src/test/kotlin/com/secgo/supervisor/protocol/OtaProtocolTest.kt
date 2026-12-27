package com.secgo.supervisor.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OtaProtocolTest {
    private val validSha = "a".repeat(64)

    @Test
    fun parsesManifestAndForcesSystemAutoInstallFalse() {
        val raw = """
            {
              "schemaVersion": 1,
              "generatedAt": "2026-12-16T10:00:00Z",
              "channel": "stable",
              "kiosk": {
                "packageName": "com.secgo.kiosk",
                "versionName": "1.1.0+8",
                "versionCode": 8,
                "sha256": "$validSha",
                "sizeBytes": 12000000,
                "urls": ["https://github.com/AkarinServer/SecGo/releases/download/v1.1.0/kiosk.apk"],
                "autoUpdate": true
              },
              "supervisor": {
                "packageName": "com.secgo.supervisor",
                "versionName": "1.0.1",
                "versionCode": 2,
                "sha256": "$validSha",
                "sizeBytes": 2000000,
                "urls": ["https://github.com/AkarinServer/SecGo/releases/download/v1.1.0/supervisor.apk"],
                "autoUpdate": true
              },
              "system": {
                "romVersion": "hst-d1-a10-20261216",
                "incremental": "2026121601",
                "targetDevice": "rk3399_hst_d1",
                "sha256": "$validSha",
                "sizeBytes": 85000000,
                "urls": ["https://ota.example.com/system.zip"],
                "autoDownload": true,
                "autoInstall": true
              }
            }
        """.trimIndent()

        val manifest = OtaManifest.parse(raw)
        assertNotNull(manifest.kiosk)
        assertNotNull(manifest.supervisor)
        assertNotNull(manifest.system)
        assertEquals(8L, manifest.kiosk?.versionCode)
        assertEquals(2L, manifest.supervisor?.versionCode)
        // Semi-automatic safety invariant: system OTA must never auto-install
        assertFalse(manifest.system!!.autoInstall)
    }

    @Test
    fun resolvesMultiMirrorPrefixesWithBuiltinAndOriginalFallback() {
        val ghUrl = "https://github.com/AkarinServer/SecGo/releases/latest/download/ota-manifest.json"
        val lanUrl = "http://192.168.31.10/ota/ota-manifest.json"
        val urls = listOf(ghUrl, lanUrl)

        val resolved = OtaPolicy.resolveCandidateUrls(
            urls,
            "https://m1.example.com/, https://m2.example.com",
        )
        assertEquals("https://m1.example.com/$ghUrl", resolved[0])
        assertEquals("https://m2.example.com/$ghUrl", resolved[1])
        assertTrue(resolved.contains("${OtaPolicy.DEFAULT_GITHUB_MIRRORS.first()}/$ghUrl"))
        assertEquals(ghUrl, resolved[resolved.size - 2])
        assertEquals(lanUrl, resolved.last())

        val directOnly = OtaPolicy.resolveCandidateUrls(urls, "direct")
        assertEquals(listOf(ghUrl, lanUrl), directOnly)
    }

    @Test
    fun blocksBadOrOlderVersionsFromAutoInstall() {
        val artifact = AppArtifact(
            packageName = OtaProtocol.KIOSK_PACKAGE,
            versionName = "1.0.1",
            versionCode = 10,
            sha256 = validSha,
            sizeBytes = 1000,
            urls = listOf("https://example.com/app.apk"),
            autoUpdate = true,
        )

        assertTrue(OtaPolicy.shouldAutoInstallApp(artifact, 9, emptySet(), true))
        assertFalse(OtaPolicy.shouldAutoInstallApp(artifact, 10, emptySet(), true))
        assertFalse(OtaPolicy.shouldAutoInstallApp(artifact, 9, setOf(10L), true))
        assertFalse(OtaPolicy.shouldAutoInstallApp(artifact, 9, emptySet(), false))
    }

    @Test
    fun evaluatesQuietWindowsIncludingOvernightWrap() {
        assertTrue(OtaPolicy.isWithinWindow(14, 0, 0))
        assertTrue(OtaPolicy.isWithinWindow(3, 2, 5))
        assertFalse(OtaPolicy.isWithinWindow(5, 2, 5))
        assertTrue(OtaPolicy.isWithinWindow(23, 22, 6))
        assertTrue(OtaPolicy.isWithinWindow(4, 22, 6))
        assertFalse(OtaPolicy.isWithinWindow(12, 22, 6))
    }

    @Test
    fun checksKioskHeartbeatSafety() {
        val now = 1_000_000L
        val safe = KioskHeartbeat(now - 5_000L, 7, "1.0.0", cartEmpty = true, hasPendingPayment = false, isForeground = true)
        val busyCart = safe.copy(cartEmpty = false)
        val pendingPay = safe.copy(hasPendingPayment = true)
        val stale = safe.copy(timestampMs = now - 300_000L)

        assertTrue(safe.isSafeForAutomaticUpgrade(now))
        assertFalse(busyCart.isSafeForAutomaticUpgrade(now))
        assertFalse(pendingPay.isSafeForAutomaticUpgrade(now))
        assertFalse(stale.isSafeForAutomaticUpgrade(now))
    }

    @Test
    fun checksSystemUpdateApplicability() {
        val sys = SystemArtifact(
            romVersion = "hst-d1-a10-20261216",
            incremental = "2026121601",
            targetDevice = "rk3399_hst_d1",
            sha256 = validSha,
            sizeBytes = 50_000_000,
            urls = listOf("https://example.com/ota.zip"),
        )
        assertTrue(OtaPolicy.isSystemUpdateApplicable(sys, "2026121401", "hst-d1-a10-20261214", "rk3399_hst_d1"))
        assertFalse(OtaPolicy.isSystemUpdateApplicable(sys, "2026121601", "hst-d1-a10-20261216", "rk3399_hst_d1"))
        assertFalse(OtaPolicy.isSystemUpdateApplicable(sys, "2026121401", "hst-d1-a10-20261214", "other_device"))
    }
}
