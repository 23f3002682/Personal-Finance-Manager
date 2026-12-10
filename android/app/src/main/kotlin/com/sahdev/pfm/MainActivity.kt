package com.sahdev.pfm

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

// Hands one statement from "Open with" / "Share" to Dart, in memory only.
// Nothing is written to storage and nothing about the file is logged.
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pending: Uri? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        ch.setMethodCallHandler { call, result ->
            if (call.method == "takePending") takePending(result) else result.notImplemented()
        }
        channel = ch
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A re-created activity, or one relaunched from Recents, gets the
        // original intent again; that file was already delivered once.
        val relaunched = savedInstanceState != null ||
            ((intent?.flags ?: 0) and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        if (!relaunched) consume(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (consume(intent)) channel?.invokeMethod("incoming", null)
    }

    // Stores the intent's content Uri as the single pending file, then
    // replaces the intent so a re-creation does not deliver it again.
    private fun consume(intent: Intent?): Boolean {
        if (intent == null) return false
        val uri = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> streamExtra(intent)
            else -> null
        }
        if (uri == null || uri.scheme != "content") return false
        pending = uri
        setIntent(Intent())
        return true
    }

    private fun streamExtra(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }

    private fun takePending(result: MethodChannel.Result) {
        val uri = pending ?: return result.success(null)
        pending = null
        Thread {
            var error: String? = null
            val reply = try {
                read(uri)
            } catch (tooLarge: TooLargeException) {
                error = "too_large"
                null
            } catch (other: Exception) {
                error = "unreadable"
                null
            }
            runOnUiThread {
                if (reply != null) result.success(reply) else result.error(error ?: "unreadable", null, null)
            }
        }.start()
    }

    private fun read(uri: Uri): Map<String, Any?>? {
        // An explicit intent skips the manifest's MIME filter, so check the
        // provider's type here. A null type is allowed: Dart sniffs the bytes.
        val type = contentResolver.getType(uri)
        if (type != null && type !in ALLOWED_MIME_TYPES) return null
        val bytes = contentResolver.openInputStream(uri)?.use { input ->
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(64 * 1024)
            var total = 0
            while (total < READ_LIMIT) {
                val n = input.read(buffer, 0, minOf(buffer.size, READ_LIMIT - total))
                if (n < 0) break
                out.write(buffer, 0, n)
                total += n
            }
            if (total > MAX_BYTES) throw TooLargeException()
            out.toByteArray()
        } ?: return null
        return mapOf("bytes" to bytes, "name" to displayName(uri), "mime" to type)
    }

    private fun displayName(uri: Uri): String {
        val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { c ->
                val index = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (index >= 0 && c.moveToFirst() && !c.isNull(index)) c.getString(index) else null
            } ?: ""
        return name.take(255)
    }

    private class TooLargeException : Exception()

    private companion object {
        const val CHANNEL = "pfm/incoming_file"
        const val MAX_BYTES = 30 * 1024 * 1024
        const val READ_LIMIT = 31_457_281

        // The five types in the manifest's intent filters.
        val ALLOWED_MIME_TYPES = setOf(
            "application/pdf",
            "text/csv",
            "text/comma-separated-values",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "application/vnd.ms-excel",
        )
    }
}
