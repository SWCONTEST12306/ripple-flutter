package com.ripple.itinerary

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

// Each feature has a separate Android Keystore alias and a no-backup file.
internal class EncryptedSettings(private val alias: String, private val filename: String) {
    private val ivSize = 12

    fun remove(context: Context) {
        keyStore().deleteEntry(alias)
        file(context).delete()
    }

    private fun keyStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun file(context: Context) = AtomicFile(File(context.noBackupFilesDir, filename))

    fun read(context: Context): JSONObject? {
        val file = file(context)
        val bytes = try {
            file.readFully()
        } catch (_: FileNotFoundException) {
            return null
        }
        val key = keyStore().getKey(alias, null) as SecretKey
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes, 0, ivSize))
        return JSONObject(cipher.doFinal(bytes, ivSize, bytes.size - ivSize).toString(Charsets.UTF_8))
    }

    fun write(context: Context, settings: JSONObject) {
        val file = file(context)
        val key = keyStore().getKey(alias, null) as? SecretKey ?: KeyGenerator
            .getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
                init(KeyGenParameterSpec.Builder(
                    alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build())
            }.generateKey()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        check(cipher.iv.size == ivSize)
        val bytes = cipher.iv + cipher.doFinal(settings.toString().toByteArray(Charsets.UTF_8))
        val stream = file.startWrite()
        try {
            stream.write(bytes)
            file.finishWrite(stream)
        } catch (error: IOException) {
            file.failWrite(stream)
            throw error
        }
    }
}

internal object ConnectionIdentity {
    private val storage = EncryptedSettings("ripple.connections.v1", "connections.enc")

    fun register(context: Context, messenger: BinaryMessenger): MethodChannel = MethodChannel(
        messenger, "ripple/connections", StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    ).apply {
        setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "read" -> result.success(storage.read(context)?.toString())
                    "save" -> {
                        storage.write(context, JSONObject(call.arguments as String))
                        result.success(null)
                    }
                    "remove" -> {
                        storage.remove(context)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("identity_storage_error", null, null)
            }
        }
    }
}
