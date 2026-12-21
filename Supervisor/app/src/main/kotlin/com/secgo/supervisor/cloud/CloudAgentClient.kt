package com.secgo.supervisor.cloud

import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

data class CloudCommand(
    val id: String,
    val type: String,
    val payload: JSONObject,
    val safeOnly: Boolean,
    val status: String,
) {
    companion object {
        fun fromJson(obj: JSONObject?): CloudCommand? {
            if (obj == null) return null
            val id = obj.optString("id", "").trim()
            val type = obj.optString("type", "").trim()
            if (id.isEmpty() || type.isEmpty()) return null
            return CloudCommand(
                id = id,
                type = type,
                payload = obj.optJSONObject("payload") ?: JSONObject(),
                safeOnly = obj.optBoolean("safeOnly", true),
                status = obj.optString("status", "pending"),
            )
        }
    }
}

data class CloudHeartbeatResponse(
    val serverTimeMs: Long,
    val configRev: Int,
    val qrRev: Int,
    val pendingCommands: List<CloudCommand>,
) {
    companion object {
        fun parse(rawJson: String): CloudHeartbeatResponse {
            val obj = JSONObject(rawJson)
            val cmds = ArrayList<CloudCommand>()
            val arr: JSONArray? = obj.optJSONArray("pendingCommands")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    CloudCommand.fromJson(arr.optJSONObject(i))?.let { cmds.add(it) }
                }
            }
            return CloudHeartbeatResponse(
                serverTimeMs = obj.optLong("serverTimeMs", 0L),
                configRev = obj.optInt("configRev", 0),
                qrRev = obj.optInt("qrRev", 0),
                pendingCommands = cmds,
            )
        }
    }
}

interface CloudHttpTransport {
    fun postJson(url: String, bearerToken: String, bodyJson: String): Pair<Int, String>
}

class DefaultCloudHttpTransport(
    private val connectTimeoutMs: Int = 8_000,
    private val readTimeoutMs: Int = 12_000,
) : CloudHttpTransport {
    override fun postJson(url: String, bearerToken: String, bodyJson: String): Pair<Int, String> {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = connectTimeoutMs
            readTimeout = readTimeoutMs
            doOutput = true
            useCaches = false
            setRequestProperty("Authorization", "Bearer $bearerToken")
            setRequestProperty("Content-Type", "application/json; charset=utf-8")
            setRequestProperty("Accept", "application/json")
        }
        return try {
            val bytes = bodyJson.toByteArray(Charsets.UTF_8)
            conn.setFixedLengthStreamingMode(bytes.size)
            conn.outputStream.use { it.write(bytes) }

            val status = conn.responseCode
            val stream = if (status in 200..299) conn.inputStream else conn.errorStream
            val body = if (stream != null) {
                BufferedReader(InputStreamReader(stream, Charsets.UTF_8)).use { it.readText() }
            } else {
                ""
            }
            status to body
        } finally {
            conn.disconnect()
        }
    }
}

/**
 * Lightweight, zero-dependency CloudServer client for SecGoSupervisor.
 *
 * Keeps the device reachable for remote reboot, OTA, watchdog control, and
 * diagnostics even if the Kiosk Flutter UI crashes or freezes.
 */
class CloudAgentClient(
    private val transport: CloudHttpTransport = DefaultCloudHttpTransport(),
) {
    fun enrollDevice(
        baseUrl: String,
        storeId: String,
        enrollKey: String,
        deviceId: String,
        label: String,
    ): String? {
        val url = buildStoreUrl(baseUrl, storeId, "/devices/enroll")
        val payload = JSONObject()
            .put("enrollKey", enrollKey)
            .put("deviceId", deviceId)
            .put("label", label)
        return try {
            val (status, body) = transport.postJson(url, "", payload.toString())
            if (status in 200..299 && body.isNotBlank()) {
                val tok = JSONObject(body).optString("deviceToken", "").trim()
                tok.takeIf { it.isNotEmpty() }
            } else {
                Log.w(TAG, "Cloud enroll failed: HTTP $status")
                null
            }
        } catch (e: Exception) {
            Log.w(TAG, "Cloud enroll error: ${e.message}")
            null
        }
    }

    fun sendHeartbeat(
        baseUrl: String,
        storeId: String,
        deviceToken: String,
        payload: JSONObject,
    ): CloudHeartbeatResponse? {
        val url = buildStoreUrl(baseUrl, storeId, "/device/heartbeat")
        return try {
            val (status, body) = transport.postJson(url, deviceToken, payload.toString())
            if (status in 200..299 && body.isNotBlank()) {
                CloudHeartbeatResponse.parse(body)
            } else {
                Log.w(TAG, "Cloud heartbeat failed: HTTP $status")
                null
            }
        } catch (e: Exception) {
            Log.w(TAG, "Cloud heartbeat error: ${e.message}")
            null
        }
    }

    fun ackCommand(
        baseUrl: String,
        storeId: String,
        deviceToken: String,
        commandId: String,
        status: String,
        result: JSONObject? = null,
    ): Boolean {
        val encodedId = URLEncoder.encode(commandId, "UTF-8").replace("+", "%20")
        val url = buildStoreUrl(baseUrl, storeId, "/device/commands/$encodedId/ack")
        val body = JSONObject().put("status", status)
        if (result != null) {
            body.put("result", result)
        }
        return try {
            val (code, _) = transport.postJson(url, deviceToken, body.toString())
            code in 200..299
        } catch (e: Exception) {
            Log.w(TAG, "Cloud command ack($commandId) error: ${e.message}")
            false
        }
    }

    companion object {
        private const val TAG = "SecGoCloudAgent"

        val SUPERVISOR_OWNED_COMMANDS: Set<String> = setOf(
            "reboot",
            "ota_check",
            "ota_system_confirm",
            "ota_system_cancel",
            "relaunch_kiosk",
            "pause_watchdog",
            "resume_watchdog",
            "update_ota_config",
        )

        fun isSupervisorOwnedCommand(type: String): Boolean = SUPERVISOR_OWNED_COMMANDS.contains(type)

        fun buildStoreUrl(baseUrl: String, storeId: String, subPath: String): String {
            val cleanBase = baseUrl.trim().trimEnd('/')
            val encodedStore = URLEncoder.encode(storeId.trim(), "UTF-8").replace("+", "%20")
            val cleanSub = if (subPath.startsWith("/")) subPath else "/$subPath"
            return "$cleanBase/api/stores/$encodedStore$cleanSub"
        }
    }
}
