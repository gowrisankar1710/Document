package com.gc100.document

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import kotlin.concurrent.thread

/** Copies files handed over by other apps and passes their paths to Flutter. */
class MainActivity : FlutterActivity() {
    private val pending = mutableListOf<String>()
    private var channel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.gc100.document/incoming").apply {
            setMethodCallHandler { call, result ->
                if (call.method == "take") {
                    result.success(pending.toList())
                    pending.clear()
                } else {
                    result.notImplemented()
                }
            }
        }
        receive(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receive(intent)
    }

    private fun receive(intent: Intent?) {
        val uri: Uri? = when (intent?.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
            else -> null
        }
        // Only content links: a file link could point into this app's own storage.
        if (uri == null || uri.scheme != "content") return
        intent?.action = Intent.ACTION_MAIN // Do not import again when the screen is recreated.
        thread {
            val path = runCatching { copy(uri) }.getOrNull() ?: return@thread
            runOnUiThread {
                pending.add(path)
                channel?.invokeMethod("ready", null)
            }
        }
    }

    private fun copy(uri: Uri): String? {
        var name = "Document"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst() && !it.isNull(0)) name = it.getString(0)
        }
        name = name.replace(Regex("[\\\\/:*?\"<>|]"), " ").trim().ifEmpty { "Document" }
        if (!name.contains('.')) name += extension(contentResolver.getType(uri))
        val dir = File(cacheDir, "incoming/${UUID.randomUUID()}").apply { mkdirs() }
        val target = File(dir, name)
        val input = contentResolver.openInputStream(uri) ?: return null
        input.use { source -> target.outputStream().use { source.copyTo(it) } }
        return target.absolutePath
    }

    private fun extension(type: String?): String = when {
        type == null -> ""
        type.endsWith("wordprocessingml.document") -> ".docx"
        type.endsWith("spreadsheetml.sheet") -> ".xlsx"
        type.endsWith("presentationml.presentation") -> ".pptx"
        type.contains("csv") || type.contains("comma-separated") -> ".csv"
        type.endsWith("markdown") -> ".md"
        type.startsWith("text/") -> ".txt"
        else -> ""
    }
}
