package com.ripple.itinerary

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.json.JSONObject

internal object ModelSettings {
    private val storage = EncryptedSettings("ripple.notification-model.v1", "notification-model.enc")

    data class Configuration(
        val url: String,
        val model: String,
        val credential: String,
    )

    @Synchronized
    fun current(context: Context): Configuration? = raw(context)?.let { saved ->
        Configuration(saved.getString("url"), saved.getString("model"), saved.getString("credential"))
    }

    @Synchronized
    fun raw(context: Context): JSONObject? = storage.read(context)

    fun register(context: Context, messenger: BinaryMessenger): MethodChannel = MethodChannel(
        messenger,
        "ripple/model",
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    ).apply {
        setMethodCallHandler { call, result ->
            try {
                handle(context, call, result)
            } catch (_: Exception) {
                result.error("model_storage_unavailable", null, null)
            }
        }
    }

    @Synchronized
    private fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "read" -> {
                val saved = current(context)
                result.success(saved?.let { mapOf("url" to it.url, "model" to it.model) })
            }
            "save" -> {
                val url = call.argument<String>("url")!!
                val model = call.argument<String>("model")!!
                val supplied = call.argument<String>("credential")
                val previous = if (supplied == null) current(context) else runCatching { current(context) }.getOrNull()
                val credential = supplied ?: previous?.takeIf { it.url == url }?.credential
                if (credential.isNullOrBlank()) {
                    result.error("credential_required", null, null)
                    return
                }
                storage.write(context, JSONObject(mapOf(
                    "url" to url, "model" to model, "credential" to credential,
                )))
                NotificationInbox.settingsChanged(context, retryFailures = previous?.let {
                    it.url == url && (it.credential != credential || it.model != model)
                } == true)
                result.success(null)
            }
            "remove" -> {
                storage.remove(context)
                NotificationInbox.settingsChanged(context)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}
