package com.musicmeta.app.musicmeta_app

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val mediaScanChannel = "com.musicmeta.app/mediascan"
    private val storageChannel = "com.musicmeta.app/storage"
    private var pendingPermissionResult: MethodChannel.Result? = null

    companion object {
        private const val REQ_MANAGE_STORAGE = 4001
        private const val REQ_LEGACY_STORAGE = 4002
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, mediaScanChannel).setMethodCallHandler { call, result ->
            if (call.method == "scanFile") {
                val path = call.argument<String>("path")
                if (path != null) {
                    MediaScannerConnection.scanFile(this, arrayOf(path), null) { _, _ -> }
                    result.success(true)
                } else {
                    result.error("INVALID_PATH", "Path is null", null)
                }
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, storageChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasStoragePermission" -> result.success(hasStoragePermission())
                "requestStoragePermission" -> requestStoragePermission(result)
                "resolveTreeUri" -> {
                    val uriStr = call.argument<String>("uri")
                    result.success(uriStr?.let { resolveTreeUri(Uri.parse(it)) })
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun hasStoragePermission(): Boolean {
        return when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R -> Environment.isExternalStorageManager()
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.M -> {
                checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED &&
                    checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
            }
            else -> true
        }
    }

    private fun requestStoragePermission(result: MethodChannel.Result) {
        if (hasStoragePermission()) {
            result.success(true)
            return
        }
        if (pendingPermissionResult != null) {
            result.error("ALREADY_ACTIVE", "Permission request already in progress", null)
            return
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            pendingPermissionResult = result
            val appIntent = Intent(
                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                Uri.parse("package:$packageName")
            )
            try {
                startActivityForResult(appIntent, REQ_MANAGE_STORAGE)
            } catch (_: ActivityNotFoundException) {
                try {
                    startActivityForResult(
                        Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
                        REQ_MANAGE_STORAGE
                    )
                } catch (_: ActivityNotFoundException) {
                    pendingPermissionResult = null
                    result.success(hasStoragePermission())
                }
            }
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            pendingPermissionResult = result
            requestPermissions(
                arrayOf(
                    Manifest.permission.READ_EXTERNAL_STORAGE,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE
                ),
                REQ_LEGACY_STORAGE
            )
        } else {
            result.success(true)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_MANAGE_STORAGE) {
            pendingPermissionResult?.success(hasStoragePermission())
            pendingPermissionResult = null
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        if (requestCode == REQ_LEGACY_STORAGE) {
            pendingPermissionResult?.success(hasStoragePermission())
            pendingPermissionResult = null
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    private fun resolveTreeUri(uri: Uri): String? {
        if (uri.scheme == "file") return uri.path
        if (!DocumentsContract.isTreeUri(uri)) return null

        val docId = try {
            DocumentsContract.getTreeDocumentId(uri)
        } catch (_: Exception) {
            return null
        }

        return when (uri.authority) {
            "com.android.externalstorage.documents" -> {
                val parts = docId.split(":", limit = 2)
                val volumeId = parts[0]
                val subPath = if (parts.size > 1) parts[1].trim('/') else ""
                val base = when {
                    "primary".equals(volumeId, ignoreCase = true) ->
                        Environment.getExternalStorageDirectory().path
                    "home".equals(volumeId, ignoreCase = true) ->
                        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS).path
                    else -> resolveVolumeRoot(volumeId)
                } ?: return null

                if (subPath.isEmpty()) base else "$base/$subPath"
            }

            "com.android.providers.downloads.documents" -> {
                when {
                    docId == "downloads" ->
                        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).path
                    docId.startsWith("raw:") -> docId.removePrefix("raw:")
                    else -> null
                }
            }

            else -> null
        }
    }

    private fun resolveVolumeRoot(volumeId: String): String? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val sm = getSystemService(Context.STORAGE_SERVICE) as? StorageManager
            val dir = sm?.storageVolumes
                ?.firstOrNull { it.uuid.equals(volumeId, ignoreCase = true) }
                ?.directory
            if (dir != null) return dir.path
        }
        val fallback = File("/storage/$volumeId")
        return if (fallback.exists()) fallback.path else null
    }
}
