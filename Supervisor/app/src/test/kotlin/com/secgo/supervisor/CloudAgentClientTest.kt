package com.secgo.supervisor

import com.secgo.supervisor.cloud.CloudAgentClient
import com.secgo.supervisor.cloud.CloudHttpTransport
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CloudAgentClientTest {

    @Test
    fun buildStoreUrlNormalizesTrailingSlashAndEncodesStoreId() {
        val url = CloudAgentClient.buildStoreUrl(
            baseUrl = "https://cloud.secgo.app///",
            storeId = "store alpha",
            subPath = "/device/heartbeat",
        )
        assertEquals("https://cloud.secgo.app/api/stores/store%20alpha/device/heartbeat", url)
    }

    @Test
    fun sendHeartbeatParsesPendingCommandsAndAcks() {
        val capturedUrls = mutableListOf<String>()
        val capturedBodies = mutableListOf<String>()
        val transport = object : CloudHttpTransport {
            override fun postJson(url: String, bearerToken: String, bodyJson: String): Pair<Int, String> {
                capturedUrls.add(url)
                capturedBodies.add(bodyJson)
                assertEquals("tok_abc123", bearerToken)
                return if (url.endsWith("/device/heartbeat")) {
                    200 to """
                        {
                          "serverTimeMs": 1700000000000,
                          "configRev": 3,
                          "qrRev": 2,
                          "pendingCommands": [
                            {
                              "id": "cmd_1",
                              "type": "reboot",
                              "payload": {"reason": "remote_admin"},
                              "safeOnly": true,
                              "status": "pending"
                            },
                            {
                              "id": "cmd_2",
                              "type": "sync_products",
                              "payload": {},
                              "safeOnly": true,
                              "status": "pending"
                            }
                          ]
                        }
                    """.trimIndent()
                } else {
                    200 to """{"ok": true}"""
                }
            }
        }

        val client = CloudAgentClient(transport)
        val res = client.sendHeartbeat(
            baseUrl = "https://cloud.secgo.app",
            storeId = "default",
            deviceToken = "tok_abc123",
            payload = JSONObject().put("agent", "supervisor"),
        )
        assertNotNull(res)
        assertEquals(3, res!!.configRev)
        assertEquals(2, res.qrRev)
        assertEquals(2, res.pendingCommands.size)
        assertEquals("reboot", res.pendingCommands[0].type)
        assertTrue(CloudAgentClient.isSupervisorOwnedCommand(res.pendingCommands[0].type))
        assertFalse(CloudAgentClient.isSupervisorOwnedCommand(res.pendingCommands[1].type))

        val acked = client.ackCommand(
            baseUrl = "https://cloud.secgo.app",
            storeId = "default",
            deviceToken = "tok_abc123",
            commandId = "cmd_1",
            status = "succeeded",
            result = JSONObject().put("rebooted", true),
        )
        assertTrue(acked)
        assertEquals(2, capturedUrls.size)
        assertTrue(capturedUrls[1].endsWith("/device/commands/cmd_1/ack"))
        val ackJson = JSONObject(capturedBodies[1])
        assertEquals("succeeded", ackJson.getString("status"))
        assertTrue(ackJson.getJSONObject("result").getBoolean("rebooted"))
    }
}
