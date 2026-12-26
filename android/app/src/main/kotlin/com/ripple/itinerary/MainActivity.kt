package com.ripple.itinerary

import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterFragmentActivity() {
    private var inboxChannel: MethodChannel? = null
    private var inboxEvents: EventChannel? = null
    private var connectionsChannel: MethodChannel? = null
    private var modelChannel: MethodChannel? = null
    private var sourcesChannel: MethodChannel? = null
    private var logChannel: MethodChannel? = null
    private var debugChannel: MethodChannel? = null
    private var textChannel: MethodChannel? = null
    private var analysisChannel: MethodChannel? = null
    private val pendingTexts = ArrayDeque<String>()
    private var imageChannel: MethodChannel? = null
    private var imageShares: EventChannel? = null
    private var changed: (() -> Unit)? = null
    private var sharedImage: (() -> Unit)? = null
    private var pickResult: MethodChannel.Result? = null
    private lateinit var pickImage: ActivityResultLauncher<PickVisualMediaRequest>

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 系统照片选择器：Android 13 及以上是 Photo Picker，旧版本自动回退。
        pickImage = registerForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
            val result = pickResult
            pickResult = null
            if (uri == null) {
                result?.success(null)
                return@registerForActivityResult
            }
            ImageSchedule.copyPicked(this, uri) { path, message ->
                if (path != null) {
                    result?.success(path)
                } else {
                    result?.error("image_unreadable", message ?: "无法读取图片。", null)
                }
            }
        }
        if (savedInstanceState == null && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
            acceptShare(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        acceptShare(intent)
    }

    private fun acceptShare(intent: Intent) {
        if (intent.action == Intent.ACTION_SEND && intent.type == "text/plain") {
            val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim()
            setIntent(Intent(this, MainActivity::class.java))
            if (!text.isNullOrEmpty()) {
                if (text.length > 4000 || pendingTexts.size >= 8) {
                    android.widget.Toast.makeText(this, "请每次分享不超过 4000 字的文本。", android.widget.Toast.LENGTH_LONG).show()
                    return
                }
                pendingTexts.addLast(text)
                textChannel?.invokeMethod("available", null)
            }
        } else if (ImageSchedule.acceptShare(this, intent)) {
            setIntent(Intent(this, MainActivity::class.java))
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "ripple/backdrop",
            BackdropViewFactory()
        )

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        analysisChannel = MethodChannel(
            messenger, "ripple/event-analysis", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).apply {
            setMethodCallHandler { call, result ->
                if (call.method == "planSummaries") {
                    NotificationExtractor.summarizePlans(applicationContext, call, result)
                } else if (call.method == "microSteps") {
                    NotificationExtractor.decomposeTask(applicationContext, call, result)
                } else if (call.method == "energy") {
                    NotificationExtractor.estimateEnergy(applicationContext, call, result)
                } else if (call.method == "analyze") {
                    NotificationExtractor.analyzeText(applicationContext, call, result)
                } else result.notImplemented()
            }
        }
        connectionsChannel = ConnectionIdentity.register(applicationContext, messenger)
        modelChannel = ModelSettings.register(applicationContext, messenger)
        sourcesChannel = NotificationSources.register(applicationContext, messenger)
        logChannel = DiagnosticLog.register(applicationContext, messenger)
        debugChannel = DebugSettings.register(applicationContext, messenger)
        textChannel = MethodChannel(messenger, "ripple/event-text").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "take" -> result.success(pendingTexts.removeFirstOrNull())
                    else -> result.notImplemented()
                }
            }
        }
        inboxChannel = MethodChannel(messenger, "ripple/notifications").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveEvent" -> NotificationInbox.saveEvent(applicationContext, call, result)
                    "inbox" -> NotificationInbox.snapshot(applicationContext, result)
                    "openSettings" -> try {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(null)
                    } catch (_: ActivityNotFoundException) {
                        result.error("settings_unavailable", null, null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        inboxEvents = EventChannel(messenger, "ripple/notifications/changes").apply {
            setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    stopObserving()
                    val listener: () -> Unit = { events.success(true) }
                    changed = listener
                    NotificationInbox.observers.add(listener)
                }

                override fun onCancel(arguments: Any?) = stopObserving()
            })
        }
        imageChannel = MethodChannel(messenger, "ripple/image-schedule").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "pick" -> openImagePicker(result)
                    "consumeShared" -> result.success(ImageSchedule.takePendingShare())
                    "analyze" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("image_missing", "缺少图片路径。", null)
                        } else {
                            ImageSchedule.analyze(applicationContext, path, result)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        imageShares = EventChannel(messenger, "ripple/image-schedule/share").apply {
            setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    stopShareObserving()
                    val listener: () -> Unit = { events.success(true) }
                    sharedImage = listener
                    ImageSchedule.observers.add(listener)
                    // 分享可能在 Dart 开始监听前就复制完成，这里补发一次。
                    if (ImageSchedule.hasPendingShare()) events.success(true)
                }

                override fun onCancel(arguments: Any?) = stopShareObserving()
            })
        }
    }

    private fun openImagePicker(result: MethodChannel.Result) {
        if (pickResult != null) {
            result.error("busy", "正在打开图片选择器。", null)
            return
        }
        pickResult = result
        try {
            pickImage.launch(
                PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
            )
        } catch (_: Exception) {
            pickResult = null
            result.error("picker_unavailable", "无法打开图片选择器。", null)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        stopObserving()
        stopShareObserving()
        textChannel?.setMethodCallHandler(null)
        textChannel = null
        analysisChannel?.setMethodCallHandler(null)
        analysisChannel = null
        inboxChannel?.setMethodCallHandler(null)
        inboxEvents?.setStreamHandler(null)
        connectionsChannel?.setMethodCallHandler(null)
        connectionsChannel = null
        modelChannel?.setMethodCallHandler(null)
        sourcesChannel?.setMethodCallHandler(null)
        logChannel?.setMethodCallHandler(null)
        debugChannel?.setMethodCallHandler(null)
        imageChannel?.setMethodCallHandler(null)
        imageShares?.setStreamHandler(null)
        inboxChannel = null
        inboxEvents = null
        modelChannel = null
        sourcesChannel = null
        logChannel = null
        debugChannel = null
        imageChannel = null
        imageShares = null
        pickResult = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun stopObserving() {
        changed?.let(NotificationInbox.observers::remove)
        changed = null
    }

    private fun stopShareObserving() {
        sharedImage?.let(ImageSchedule.observers::remove)
        sharedImage = null
    }
}
