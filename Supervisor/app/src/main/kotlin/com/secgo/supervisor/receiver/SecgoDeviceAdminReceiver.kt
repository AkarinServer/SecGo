package com.secgo.supervisor.receiver

import android.app.admin.DeviceAdminReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.util.Log

class SecgoDeviceAdminReceiver : DeviceAdminReceiver() {
    override fun onEnabled(context: Context, intent: Intent) {
        super.onEnabled(context, intent)
        Log.i("SecGoDeviceAdmin", "Device admin / owner enabled")
    }

    companion object {
        fun componentName(context: Context): ComponentName {
            return ComponentName(context.applicationContext, SecgoDeviceAdminReceiver::class.java)
        }
    }
}
