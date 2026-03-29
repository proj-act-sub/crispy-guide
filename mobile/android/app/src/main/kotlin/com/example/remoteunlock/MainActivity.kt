package com.example.remoteunlock

import android.content.Context
import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity

/**
 * Acquires a WifiManager.MulticastLock so that the Android kernel
 * forwards multicast packets to our app.
 *
 * Without this lock, all multicast UDP packets (including our discovery
 * announces on 224.0.0.167:53317) are silently dropped by the kernel.
 * This is the same approach used by LocalSend for multicast discovery.
 *
 * The lock is held for the lifetime of the activity. It is
 * reference-counted by Android, so it is safe to acquire it once.
 */
class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun onStart() {
        super.onStart()
        acquireMulticastLock()
    }

    override fun onStop() {
        releaseMulticastLock()
        super.onStop()
    }

    private fun acquireMulticastLock() {
        if (multicastLock?.isHeld == true) return
        val wifiManager =
            applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                ?: return
        multicastLock = wifiManager
            .createMulticastLock("remoteunlock_multicast")
            .also {
                it.setReferenceCounted(false)
                it.acquire()
            }
    }

    private fun releaseMulticastLock() {
        multicastLock?.takeIf { it.isHeld }?.release()
        multicastLock = null
    }
}
