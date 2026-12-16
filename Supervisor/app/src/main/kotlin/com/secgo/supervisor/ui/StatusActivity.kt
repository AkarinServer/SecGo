package com.secgo.supervisor.ui

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import com.secgo.supervisor.protocol.OtaProtocol
import com.secgo.supervisor.service.SupervisorDaemonService
import org.json.JSONObject

class StatusActivity : AppCompatActivity() {
    private lateinit var statusText: TextView
    private var receiver: BroadcastReceiver? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(32, 32, 32, 32)
        }

        val btnRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
        }

        val checkBtn = Button(this).apply {
            text = "立即检查 OTA"
            setOnClickListener {
                SupervisorDaemonService.startServiceCompat(
                    this@StatusActivity,
                    Intent(this@StatusActivity, SupervisorDaemonService::class.java).apply {
                        action = OtaProtocol.ACTION_CHECK_NOW
                    },
                )
            }
        }

        val launchKioskBtn = Button(this).apply {
            text = "启动 Kiosk"
            setOnClickListener {
                val launch = packageManager.getLaunchIntentForPackage(OtaProtocol.KIOSK_PACKAGE)
                if (launch != null) {
                    launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(launch)
                }
            }
        }

        val refreshBtn = Button(this).apply {
            text = "刷新状态"
            setOnClickListener { requestStatus() }
        }

        btnRow.addView(checkBtn)
        btnRow.addView(launchKioskBtn)
        btnRow.addView(refreshBtn)
        root.addView(btnRow)

        statusText = TextView(this).apply {
            textSize = 14f
            setPadding(0, 24, 0, 0)
            text = "正在连接 Supervisor 守护服务..."
        }
        val scroll = ScrollView(this).apply {
            addView(statusText)
        }
        root.addView(scroll)
        setContentView(root)

        receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val raw = intent.getStringExtra(OtaProtocol.EXTRA_PAYLOAD_JSON) ?: return
                try {
                    val pretty = JSONObject(raw).toString(2)
                    statusText.text = pretty
                } catch (_: Exception) {
                    statusText.text = raw
                }
            }
        }

        val filter = IntentFilter(SupervisorDaemonService.LOCAL_ACTION_STATUS_UPDATED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(receiver, filter)
        }

        requestStatus()
    }

    override fun onDestroy() {
        receiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {
            }
        }
        super.onDestroy()
    }

    private fun requestStatus() {
        SupervisorDaemonService.startServiceCompat(
            this,
            Intent(this, SupervisorDaemonService::class.java).apply {
                action = OtaProtocol.ACTION_REQUEST_STATUS
            },
        )
    }
}
