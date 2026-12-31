package com.example.emberchat

import android.app.*
import android.app.job.*
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

// The activity and JobService share one engine and therefore one AppStore.
// All entry points run on the Android main thread, including a cold start.
internal object WorldRuntime {
    private const val JOB = 46021
    private const val CHANNEL = "pyre_world"
    private const val TOKEN = "world_token"
    private var instance: FlutterEngine? = null
    private lateinit var bridge: MethodChannel
    private var ready = false
    private var visible = false
    private var pendingChat: String? = null
    private var job: WorldJobService? = null
    private var dispatched = false

    fun engine(context: Context): FlutterEngine {
        instance?.let { return it }
        val app = context.applicationContext
        val engine = FlutterEngine(app)
        instance = engine
        bridge = MethodChannel(engine.dartExecutor.binaryMessenger, "pyre/world")
        bridge.setMethodCallHandler { call, result ->
            when (call.method) {
                "ready" -> {
                    ready = true
                    result.success(visible)
                    dispatch()
                }
                "schedule" -> {
                    val scheduler = app.getSystemService(JobScheduler::class.java)
                    val enabled = call.arguments == true
                    if (!enabled) scheduler.cancel(JOB)
                    else if (scheduler.getPendingJob(JOB) == null) {
                        val info = JobInfo.Builder(JOB, ComponentName(app, WorldJobService::class.java))
                            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                            .setPeriodic(60 * 60 * 1000L)
                            .setPersisted(true)
                            .build()
                        if (scheduler.schedule(info) != JobScheduler.RESULT_SUCCESS) {
                            result.error("schedule", "JobScheduler rejected job", null)
                            return@setMethodCallHandler
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        return engine
    }

    fun foreground(value: Boolean) {
        visible = value
        if (value) job?.finish()
        if (ready) {
            bridge.invokeMethod("visible", value)
            dispatch()
        }
    }

    fun consume(context: Context, intent: Intent?) {
        val token = intent?.getStringExtra(TOKEN) ?: return
        intent.removeExtra(TOKEN)
        val prefs = context.getSharedPreferences(CHANNEL, Context.MODE_PRIVATE)
        val id = prefs.getString("tap:$token", null) ?: return
        prefs.edit().remove("tap:$token").apply()
        pendingChat = id
        dispatch()
    }

    fun start(service: WorldJobService): Boolean {
        if (visible || job != null) return false
        engine(service)
        job = service
        dispatch()
        return true
    }

    fun stop(service: WorldJobService) {
        if (job !== service) return
        job = null
        dispatched = false
        if (ready) bridge.invokeMethod("cancel", null)
    }

    private fun dispatch() {
        if (!ready) return
        if (visible) {
            pendingChat?.let {
                pendingChat = null
                bridge.invokeMethod("open", it)
            }
            return
        }
        val current = job ?: return
        if (dispatched) return
        dispatched = true
        bridge.invokeMethod("tick", null, object : MethodChannel.Result {
            override fun success(result: Any?) {
                if (job !== current) return
                try {
                    val data = result as? Map<*, *> ?: return
                    val id = data["id"] as? String ?: return
                    val name = data["name"] as? String ?: return
                    if (!visible) notifyChat(current, id, name)
                } finally {
                    current.finish()
                }
            }
            override fun error(code: String, message: String?, details: Any?) = current.finish()
            override fun notImplemented() = current.finish()
        })
    }

    @Suppress("DEPRECATION")
    private fun notifyChat(context: Context, id: String, name: String) {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(
                CHANNEL, "Живой мир", NotificationManager.IMPORTANCE_DEFAULT))
        }
        val token = UUID.randomUUID().toString()
        val prefs = context.getSharedPreferences(CHANNEL, Context.MODE_PRIVATE)
        val edit = prefs.edit()
        for ((key, value) in prefs.all) {
            if (value == id) edit.remove(key)
        }
        edit.putString("tap:$token", id).apply()
        val intent = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(TOKEN, token)
        val tap = PendingIntent.getActivity(context, id.hashCode(), intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context, CHANNEL)
            else Notification.Builder(context)
        val notification = builder.setSmallIcon(android.R.drawable.ic_dialog_email)
            .setContentTitle(name).setContentText("Новое сообщение")
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setContentIntent(tap).setAutoCancel(true).build()
        try {
            manager.notify(id, JOB, notification)
        } catch (_: SecurityException) {
            // Permission may have been withdrawn after the check.
        }
    }
}

class WorldJobService : JobService() {
    private val handler = Handler(Looper.getMainLooper())
    private var active: JobParameters? = null
    private val timeout = Runnable { finish() }
    override fun onStartJob(params: JobParameters): Boolean {
        if (!WorldRuntime.start(this)) return false
        active = params
        handler.postDelayed(timeout, 120_000L)
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        handler.removeCallbacks(timeout)
        active = null
        WorldRuntime.stop(this)
        return false
    }

    internal fun finish() {
        val params = active ?: return
        onStopJob(params)
        jobFinished(params, false)
    }
}
