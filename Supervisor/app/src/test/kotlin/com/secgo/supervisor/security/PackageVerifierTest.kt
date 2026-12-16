package com.secgo.supervisor.security

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class PackageVerifierTest {
    @Test
    fun computesAndVerifiesSha256() {
        val temp = File.createTempFile("secgo_sha_test", ".bin")
        try {
            temp.writeText("secgo-ota-test")
            val expected = "cfe636b448c385fdf23ee2eb66fa03c961f04fd1f4f4643ca03d0efd3a19bcc7"
            val actual = PackageVerifier.computeSha256(temp)
            assertEquals(expected, actual)
            assertTrue(PackageVerifier.verifySha256(temp, expected.uppercase()))
            assertFalse(PackageVerifier.verifySha256(temp, "0".repeat(64)))
        } finally {
            temp.delete()
        }
    }
}
