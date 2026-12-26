package top.jtmonster.jhentai

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps the process in the foreground while the Dart LAN endpoint is serving.
 *
 * Type `connectedDevice` (talking to other devices over the network) has no
 * run-time limit; `dataSync` is capped at 6 hours a day since Android 15. The
 * server itself lives in the Flutter engine, so the service never restarts on
 * its own (START_NOT_STICKY) and ends with the engine.
 */
class LanHostService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            LanHost.onStopAction()
            // Stopping now would crash if a foreground start is still queued;
            // that start stops the service once it is in the foreground.
            if (LanHost.startPending) {
                LanHost.stopWhenStarted = true
            } else {
                stopSelf()
            }
            return START_NOT_STICKY
        }
        if (intent == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            val notification = buildNotification(
                intent.getStringExtra(EXTRA_TITLE) ?: "LAN sharing",
                intent.getStringExtra(EXTRA_TEXT) ?: "",
                intent.getStringExtra(EXTRA_STOP) ?: "Stop"
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            LanHost.onStartHandled()
            if (LanHost.stopWhenStarted) {
                // A newer queued start keeps the service until it is handled.
                stopSelf(startId)
            }
        } catch (error: Exception) {
            Log.w(TAG, "LAN foreground service was not allowed", error)
            satisfyForegroundContract()
            LanHost.onStartHandled()
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    /**
     * A service started with startForegroundService must reach startForeground
     * before it stops, or the system kills the app. After a failed start, try
     * once more with what needs the fewest permissions.
     */
    private fun satisfyForegroundContract() {
        try {
            val notification = buildNotification("LAN sharing", "", "Stop")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (error: Exception) {
            Log.w(TAG, "Fallback foreground start failed", error)
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        LanHost.stop(this)
        super.onTaskRemoved(rootIntent)
    }

    private fun buildNotification(title: String, text: String, stop: String): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL_ID, title, NotificationManager.IMPORTANCE_LOW)
            )
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val immutable = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            immutable
        )
        val stopIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, LanHostService::class.java).setAction(ACTION_STOP),
            immutable
        )
        @Suppress("DEPRECATION")
        return builder
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setContentIntent(open)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(0, stop, stopIntent).build())
            .build()
    }

    companion object {
        private const val TAG = "LanHostService"
        private const val CHANNEL_ID = "lan_hosting"
        private const val NOTIFICATION_ID = 0x4C414E
        const val ACTION_STOP = "top.jtmonster.jhentai.action.STOP_LAN_HOSTING"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_STOP = "stop"
    }
}

/** The `lan_host` method channel, the multicast lock and service start/stop. */
object LanHost {
    private const val CHANNEL = "top.jtmonster.jhentai/lan_host"
    private const val PERMISSION_REQUEST = 0x4C41

    private var channel: MethodChannel? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var lowLatencyLock: WifiManager.WifiLock? = null
    private var labels: Map<String, String> = emptyMap()
    private var askedForNotifications = false

    // Only touched on the main thread: starts requested with
    // startForegroundService that the service has not handled yet.
    private var pendingStarts = 0
    val startPending: Boolean get() = pendingStarts > 0
    var stopWhenStarted = false

    fun onStartHandled() {
        pendingStarts = (pendingStarts - 1).coerceAtLeast(0)
    }

    fun attach(activity: Activity, messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        @Suppress("UNCHECKED_CAST")
                        labels = call.arguments as? Map<String, String> ?: emptyMap()
                        result.success(start(activity))
                    }
                    "stop" -> {
                        stop(activity)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** The engine, and with it the LAN server, is going away. */
    fun detach(context: Context) {
        stop(context)
        channel?.setMethodCallHandler(null)
        channel = null
    }

    fun onRequestPermissionsResult(activity: Activity, requestCode: Int, grantResults: IntArray) {
        if (requestCode != PERMISSION_REQUEST || multicastLock == null) {
            return
        }
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            // Post the notification that was suppressed until now.
            startService(activity)
        } else {
            channel?.invokeMethod("notificationPermissionDenied", null)
        }
    }

    fun onStopAction() {
        releaseMulticastLock()
        channel?.invokeMethod("stopRequested", null)
    }

    fun stop(context: Context) {
        releaseMulticastLock()
        if (startPending) {
            // onStartCommand calls startForeground first, then stops itself.
            stopWhenStarted = true
        } else {
            context.stopService(Intent(context, LanHostService::class.java))
        }
    }

    private fun start(activity: Activity): Boolean {
        // Discovery needs multicast whether or not the service may start.
        acquireMulticastLock(activity)
        requestNotificationPermission(activity)
        return startService(activity)
    }

    private fun startService(context: Context): Boolean {
        val intent = Intent(context, LanHostService::class.java)
            .putExtra(LanHostService.EXTRA_TITLE, labels["title"])
            .putExtra(LanHostService.EXTRA_TEXT, labels["text"])
            .putExtra(LanHostService.EXTRA_STOP, labels["stop"])
        stopWhenStarted = false
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
                pendingStarts++
            } else {
                context.startService(intent)
            }
            true
        } catch (error: Exception) {
            // Android 12+ refuses starts from the background; Dart retries on resume.
            Log.w("LanHost", "LAN foreground service was not started", error)
            false
        }
    }

    // A denied permission only hides the notification; hosting still works.
    private fun requestNotificationPermission(activity: Activity) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || askedForNotifications) {
            return
        }
        askedForNotifications = true
        if (activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            activity.requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                PERMISSION_REQUEST
            )
        }
    }

    private fun acquireMulticastLock(context: Context) {
        if (multicastLock != null) {
            return
        }
        val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        multicastLock = wifi?.createMulticastLock("jhentai-lan")?.apply {
            setReferenceCounted(false)
            acquire()
        }
        acquireLowLatencyLock(wifi)
    }

    // Wi-Fi power save delays every small packet by up to a beacon interval.
    // The system applies this lock only while the app is in the foreground with
    // the screen on, so it costs nothing in the background.
    private fun acquireLowLatencyLock(wifi: WifiManager?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || lowLatencyLock != null) {
            return
        }
        try {
            lowLatencyLock = wifi?.createWifiLock(
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY,
                "jhentai-lan"
            )?.apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (error: Exception) {
            Log.w("LanHost", "Low latency Wi-Fi is not available", error)
        }
    }

    private fun releaseMulticastLock() {
        multicastLock?.let { if (it.isHeld) it.release() }
        multicastLock = null
        lowLatencyLock?.let { if (it.isHeld) it.release() }
        lowLatencyLock = null
    }
}
