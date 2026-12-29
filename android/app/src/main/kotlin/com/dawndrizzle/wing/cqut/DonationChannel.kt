package com.dawndrizzle.wing.cqut

import android.Manifest
import android.annotation.TargetApi
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.Locale

internal class DonationChannel(private val activity: FlutterActivity) {
  private data class SaveRequest(
    val bytes: ByteArray,
    val fileName: String,
    val mimeType: String,
    val result: MethodChannel.Result,
  )

  private val storageRequestCode = 4204
  private var pendingRequest: SaveRequest? = null

  fun register(messenger: BinaryMessenger) {
    MethodChannel(messenger, "cqut/donation").setMethodCallHandler { call, result ->
      if (call.method == "openAlipay") {
        val url = call.argument<String>("url")
        result.success(!url.isNullOrBlank() && openAlipay(url))
        return@setMethodCallHandler
      }
      if (call.method == "openWeChatScanner") {
        result.success(openWeChatScanner())
        return@setMethodCallHandler
      }
      if (call.method != "saveImage") {
        result.notImplemented()
        return@setMethodCallHandler
      }
      val bytes = call.argument<ByteArray>("bytes")
      val fileName = call.argument<String>("fileName")
      val extension = fileName?.substringAfterLast('.', "")?.lowercase(Locale.ROOT)
      val mimeType = extension?.let { MimeTypeMap.getSingleton().getMimeTypeFromExtension(it) }
      if (bytes == null || bytes.isEmpty() || fileName.isNullOrBlank() ||
        '/' in fileName || '\\' in fileName || mimeType == null || !mimeType.startsWith("image/")
      ) {
        result.error("invalid_arguments", "图片或文件名无效", null)
        return@setMethodCallHandler
      }

      val request = SaveRequest(bytes, fileName, mimeType, result)
      val permission = Manifest.permission.WRITE_EXTERNAL_STORAGE
      if (Build.VERSION.SDK_INT in Build.VERSION_CODES.M until Build.VERSION_CODES.Q &&
        activity.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED
      ) {
        if (pendingRequest != null) {
          result.error("save_in_progress", "已有图片保存操作正在进行", null)
        } else {
          pendingRequest = request
          activity.requestPermissions(arrayOf(permission), storageRequestCode)
        }
      } else {
        save(request)
      }
    }
  }

  private fun openAlipay(url: String): Boolean = startExternalActivity(
    Intent(Intent.ACTION_VIEW, Uri.parse(url)).setPackage("com.eg.android.AlipayGphone"),
  )

  private fun openWeChatScanner(): Boolean = startExternalActivity(
    Intent()
      .setClassName("com.tencent.mm", "com.tencent.mm.ui.LauncherUI")
      .putExtra("LauncherUI.From.Scaner.Shortcut", true)
      .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
  )

  private fun startExternalActivity(intent: Intent): Boolean {
    return try {
      activity.startActivity(intent)
      true
    } catch (_: ActivityNotFoundException) {
      false
    } catch (_: SecurityException) {
      false
    }
  }

  fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) {
    if (requestCode != storageRequestCode) return
    val request = pendingRequest ?: return
    pendingRequest = null
    if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
      save(request)
    } else {
      request.result.error("permission_denied", "没有保存图片到相册的权限", null)
    }
  }

  private fun save(request: SaveRequest) {
    Thread {
      try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
          saveToMediaStore(request)
          request.result.success(true)
        } else {
          saveAndScan(request)
        }
      } catch (error: SecurityException) {
        request.result.error("permission_denied", "没有保存图片到相册的权限", null)
      } catch (error: Exception) {
        request.result.error("save_failed", error.localizedMessage, null)
      }
    }.start()
  }

  @TargetApi(Build.VERSION_CODES.Q)
  private fun saveToMediaStore(request: SaveRequest) {
    val values = ContentValues().apply {
      put(MediaStore.Images.Media.DISPLAY_NAME, request.fileName)
      put(MediaStore.Images.Media.MIME_TYPE, request.mimeType)
      put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/CQUT-Helper")
      put(MediaStore.Images.Media.IS_PENDING, 1)
    }
    val resolver = activity.contentResolver
    val collection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    val uri = resolver.insert(collection, values) ?: throw IOException("无法创建相册图片")
    try {
      resolver.openOutputStream(uri)?.use { it.write(request.bytes) }
        ?: throw IOException("无法写入相册图片")
      values.clear()
      values.put(MediaStore.Images.Media.IS_PENDING, 0)
      if (resolver.update(uri, values, null, null) == 0) {
        throw IOException("无法发布相册图片")
      }
    } catch (error: Exception) {
      runCatching { resolver.delete(uri, null, null) }
      throw error
    }
  }

  @Suppress("DEPRECATION")
  private fun saveAndScan(request: SaveRequest) {
    val directory = File(
      Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
      "CQUT-Helper",
    )
    if (!directory.mkdirs() && !directory.isDirectory) {
      throw IOException("无法创建相册目录")
    }
    val prefix = request.fileName.substringBeforeLast('.') + "-cqut-"
    val suffix = "." + request.fileName.substringAfterLast('.')
    val file = File.createTempFile(prefix, suffix, directory)
    try {
      file.writeBytes(request.bytes)
      MediaScannerConnection.scanFile(
        activity.applicationContext,
        arrayOf(file.absolutePath),
        arrayOf(request.mimeType),
      ) { _, uri ->
        if (uri == null) {
          file.delete()
          request.result.error("save_failed", "无法将图片添加到相册", null)
        } else {
          request.result.success(true)
        }
      }
    } catch (error: Exception) {
      file.delete()
      throw error
    }
  }
}
