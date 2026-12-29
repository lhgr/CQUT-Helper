package com.dawndrizzle.wing.cqut

import android.app.DownloadManager
import android.app.ActivityManager
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.BatteryManager
import android.os.Environment
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import java.io.ByteArrayOutputStream
import java.io.IOException
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.dawndrizzle.wing.cqut.widget.WidgetNavigationPendingIntent
import com.dawndrizzle.wing.cqut.widget.WidgetNativeLog
import com.dawndrizzle.wing.cqut.widget.WidgetRefreshCoordinator

class MainActivity : FlutterActivity() {
  private val channelName = "cqut/downloads"
  private val powerChannelName = "cqut/power"
  private val navigationChannelName = "cqut/navigation"
  private val documentChannelName = "cqut/documents"
  private val donationChannel = DonationChannel(this)
  private val createDocumentRequestCode = 4201
  private val openDocumentRequestCode = 4202
  private val openFontRequestCode = 4203
  private var navigationChannel: MethodChannel? = null
  private var pendingWidgetNavigation: Map<String, Any?>? = null
  private var pendingDocumentResult: MethodChannel.Result? = null
  private var pendingDocumentContent: String? = null
  private var pendingFontMaxBytes = 0

  override fun onResume() {
    super.onResume()
    try {
      WidgetRefreshCoordinator.forceRebind(applicationContext, "activity_resumed")
    } catch (error: RuntimeException) {
      // A launcher-side widget failure must never prevent the app from opening.
      WidgetNativeLog.error(
        applicationContext,
        "event=activity_resume_rebind_failed",
        error,
      )
    }
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    pendingWidgetNavigation = parseWidgetNavigation(intent)
    donationChannel.register(flutterEngine.dartExecutor.binaryMessenger)

    navigationChannel =
      MethodChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        navigationChannelName,
      ).apply {
        setMethodCallHandler { call, result ->
          when (call.method) {
            "getInitialWidgetNavigation" -> {
              result.success(pendingWidgetNavigation)
              pendingWidgetNavigation = null
            }
            else -> result.notImplemented()
          }
        }
      }

    MethodChannel(
      flutterEngine.dartExecutor.binaryMessenger,
      documentChannelName,
    ).setMethodCallHandler { call, result ->
      if (pendingDocumentResult != null) {
        result.error("DOCUMENT_BUSY", "another document request is active", null)
        return@setMethodCallHandler
      }
      when (call.method) {
        "createTextDocument" -> {
          val fileName = call.argument<String>("fileName")
          val mimeType = call.argument<String>("mimeType") ?: "application/json"
          val content = call.argument<String>("content")
          if (fileName.isNullOrBlank() || content == null) {
            result.error("INVALID_ARGS", "fileName/content is required", null)
            return@setMethodCallHandler
          }
          pendingDocumentResult = result
          pendingDocumentContent = content
          val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
            putExtra(Intent.EXTRA_TITLE, fileName)
          }
          startActivityForResult(intent, createDocumentRequestCode)
        }
        "openTextDocument" -> {
          val mimeType = call.argument<String>("mimeType") ?: "application/json"
          pendingDocumentResult = result
          val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
          }
          startActivityForResult(intent, openDocumentRequestCode)
        }
        "pickCustomFont" -> {
          val maxBytes = call.argument<Int>("maxBytes")
          if (maxBytes == null || maxBytes <= 0) {
            result.error("INVALID_ARGS", "缺少字体文件大小上限", null)
            return@setMethodCallHandler
          }
          val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(
              "font/ttf", "font/otf", "application/x-font-ttf", "application/x-font-otf",
              "application/vnd.ms-opentype", "application/octet-stream",
            ))
          }
          pendingFontMaxBytes = maxBytes
          pendingDocumentResult = result
          try {
            startActivityForResult(intent, openFontRequestCode)
          } catch (error: RuntimeException) {
            pendingDocumentResult = null
            pendingFontMaxBytes = 0
            result.error("document_unavailable", "无法显示文件选择器", null)
          }
        }
        else -> result.notImplemented()
      }
    }

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
      .setMethodCallHandler { call, result ->
        when (call.method) {
          "enqueueDownload" -> {
            val url = call.argument<String>("url")
            val fileName = call.argument<String>("fileName")

            if (url.isNullOrBlank() || fileName.isNullOrBlank()) {
              result.error("INVALID_ARGS", "url/fileName is required", null)
              return@setMethodCallHandler
            }

            try {
              val request = DownloadManager.Request(Uri.parse(url))
                .setTitle(fileName)
                .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                .setAllowedOverMetered(true)
                .setAllowedOverRoaming(true)
                .setDestinationInExternalPublicDir(
                  Environment.DIRECTORY_DOWNLOADS,
                  "CQUT-Helper/$fileName",
                )

              val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
              val downloadId = manager.enqueue(request)

              val downloadsDir =
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).absolutePath
              val savePath = "$downloadsDir/CQUT-Helper/$fileName"

              val map: HashMap<String, Any> = hashMapOf(
                "downloadId" to downloadId,
                "path" to savePath,
              )
              result.success(map)
            } catch (e: Exception) {
              result.error("DOWNLOAD_FAILED", e.toString(), null)
            }
          }

          "exportToDownloads" -> {
            val srcPath = call.argument<String>("srcPath")
            val fileName = call.argument<String>("fileName")
            val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"

            if (srcPath.isNullOrBlank() || fileName.isNullOrBlank()) {
              result.error("INVALID_ARGS", "srcPath/fileName is required", null)
              return@setMethodCallHandler
            }

            try {
              val src = java.io.File(srcPath)
              if (!src.exists() || !src.isFile) {
                result.error("NOT_FOUND", "source file not found", null)
                return@setMethodCallHandler
              }

              val savedPath = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                  put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                  put(MediaStore.Downloads.MIME_TYPE, mimeType)
                  put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/CQUT-Helper")
                  put(MediaStore.Downloads.IS_PENDING, 1)
                }

                val collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                val uri = contentResolver.insert(collection, values)
                  ?: throw IllegalStateException("failed to create downloads item")

                contentResolver.openOutputStream(uri)?.use { out ->
                  src.inputStream().use { input ->
                    input.copyTo(out)
                  }
                } ?: throw IllegalStateException("failed to open output stream")

                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)

                "/Download/CQUT-Helper/$fileName"
              } else {
                val dir = java.io.File(
                  Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                  "CQUT-Helper",
                )
                if (!dir.exists()) {
                  dir.mkdirs()
                }
                val dst = java.io.File(dir, fileName)
                src.inputStream().use { input ->
                  dst.outputStream().use { out ->
                    input.copyTo(out)
                  }
                }
                dst.absolutePath
              }

              val map: HashMap<String, Any> = hashMapOf(
                "path" to savedPath,
              )
              result.success(map)
            } catch (e: Exception) {
              result.error("EXPORT_FAILED", e.toString(), null)
            }
          }

          else -> result.notImplemented()
        }
      }

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, powerChannelName)
      .setMethodCallHandler { call, result ->
        fun tryStart(intent: Intent): Boolean {
          return try {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
          } catch (_: Exception) {
            false
          }
        }

        when (call.method) {
          "manufacturer" -> {
            result.success("${Build.MANUFACTURER} ${Build.BRAND}".trim())
          }

          "isIgnoringBatteryOptimizations" -> {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
              result.success(null)
              return@setMethodCallHandler
            }
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            result.success(pm.isIgnoringBatteryOptimizations(packageName))
          }

          "isBackgroundRestricted" -> {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
              result.success(null)
              return@setMethodCallHandler
            }
            val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            result.success(am.isBackgroundRestricted)
          }

          "batteryLevel" -> {
            val intent =
              applicationContext.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            if (intent == null) {
              result.success(null)
              return@setMethodCallHandler
            }
            val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
            if (level < 0 || scale <= 0) {
              result.success(null)
              return@setMethodCallHandler
            }
            val percent = ((level.toDouble() / scale.toDouble()) * 100.0).toInt()
            result.success(percent)
          }

          "isPowerSaveMode" -> {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            result.success(pm.isPowerSaveMode)
          }

          "isUnmeteredNetwork" -> {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val network = cm.activeNetwork
            if (network == null) {
              result.success(null)
              return@setMethodCallHandler
            }
            val caps = cm.getNetworkCapabilities(network)
            if (caps == null) {
              result.success(null)
              return@setMethodCallHandler
            }
            result.success(caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED))
          }

          "isLowRamDevice" -> {
            val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            result.success(am.isLowRamDevice)
          }

          "requestIgnoreBatteryOptimizations" -> {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
              result.success(false)
              return@setMethodCallHandler
            }
            val intent = Intent(
              Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
              Uri.parse("package:$packageName"),
            )
            result.success(tryStart(intent))
          }

          "openBatteryOptimizationSettings" -> {
            val intents = mutableListOf<Intent>()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
              intents.add(
                Intent(
                  Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                  Uri.parse("package:$packageName"),
                ),
              )
            }
            intents.add(
              Intent().setComponent(
                ComponentName(
                  "com.miui.powerkeeper",
                  "com.miui.powerkeeper.ui.HiddenAppsConfigActivity",
                ),
              ).putExtra("package_name", packageName)
                .putExtra("package_label", applicationInfo.loadLabel(packageManager).toString()),
            )
            intents.add(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))

            var ok = false
            for (i in intents) {
              if (tryStart(i)) {
                ok = true
                break
              }
            }
            if (!ok) {
              val fallback = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName"),
              )
              ok = tryStart(fallback)
            }
            result.success(ok)
          }

          "openAppDetailsSettings" -> {
            val intent = Intent(
              Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
              Uri.parse("package:$packageName"),
            )
            result.success(tryStart(intent))
          }

          "openAutoStartSettings" -> {
            val intents = listOf(
              Intent().setComponent(
                ComponentName(
                  "com.miui.securitycenter",
                  "com.miui.permcenter.autostart.AutoStartManagementActivity",
                ),
              ),
              Intent().setComponent(
                ComponentName(
                  "com.huawei.systemmanager",
                  "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
                ),
              ),
              Intent().setComponent(
                ComponentName(
                  "com.huawei.systemmanager",
                  "com.huawei.systemmanager.optimize.process.ProtectActivity",
                ),
              ),
              Intent().setComponent(
                ComponentName(
                  "com.oppo.safe",
                  "com.oppo.safe.permission.startup.StartupAppListActivity",
                ),
              ),
              Intent().setComponent(
                ComponentName(
                  "com.coloros.safecenter",
                  "com.coloros.safecenter.permission.startup.StartupAppListActivity",
                ),
              ),
              Intent().setComponent(
                ComponentName(
                  "com.vivo.permissionmanager",
                  "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
                ),
              ),
              Intent().setComponent(
                ComponentName(
                  "com.samsung.android.lool",
                  "com.samsung.android.sm.ui.battery.BatteryActivity",
                ),
              ),
            )

            var ok = false
            for (i in intents) {
              if (tryStart(i)) {
                ok = true
                break
              }
            }
            if (!ok) {
              val fallback = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName"),
              )
              ok = tryStart(fallback)
            }
            result.success(ok)
          }

          else -> result.notImplemented()
        }
      }

  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    setIntent(intent)
    val navigation = parseWidgetNavigation(intent) ?: return
    val channel = navigationChannel
    if (channel == null) {
      pendingWidgetNavigation = navigation
    } else {
      channel.invokeMethod("widgetNavigation", navigation)
    }
  }

  override fun onRequestPermissionsResult(
    requestCode: Int,
    permissions: Array<out String>,
    grantResults: IntArray,
  ) {
    super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    donationChannel.onRequestPermissionsResult(requestCode, grantResults)
  }

  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
    super.onActivityResult(requestCode, resultCode, data)
    if (requestCode != createDocumentRequestCode && requestCode != openDocumentRequestCode &&
      requestCode != openFontRequestCode
    ) {
      return
    }
    val result = pendingDocumentResult ?: return
    val maxFontBytes = pendingFontMaxBytes
    pendingFontMaxBytes = 0
    if (resultCode != RESULT_OK || data?.data == null) {
      pendingDocumentResult = null
      pendingDocumentContent = null
      result.success(null)
      return
    }
    val uri = data.data!!
    if (requestCode == openFontRequestCode) {
      readFontDocument(uri, maxFontBytes, result)
      return
    }
    pendingDocumentResult = null
    try {
      if (requestCode == createDocumentRequestCode) {
        val content = pendingDocumentContent ?: ""
        contentResolver.openOutputStream(uri, "wt")?.bufferedWriter(Charsets.UTF_8).use { writer ->
          if (writer == null) throw IllegalStateException("cannot open document for writing")
          writer.write(content)
        }
        pendingDocumentContent = null
        result.success(uri.toString())
      } else {
        val content = contentResolver.openInputStream(uri)?.bufferedReader(Charsets.UTF_8).use { reader ->
          if (reader == null) throw IllegalStateException("cannot open document for reading")
          val text = reader.readText()
          if (text.length > 5 * 1024 * 1024) {
            throw IllegalArgumentException("backup file is too large")
          }
          text
        }
        result.success(content)
      }
    } catch (error: Exception) {
      pendingDocumentContent = null
      result.error("DOCUMENT_FAILED", error.toString(), null)
    }
  }

  private fun readFontDocument(uri: Uri, maxBytes: Int, result: MethodChannel.Result) {
    fun complete(reply: () -> Unit) {
      runOnUiThread {
        pendingDocumentResult = null
        reply()
      }
    }

    Thread {
      try {
        val displayName = contentResolver.query(
          uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null,
        )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
        val fileName = (displayName ?: uri.lastPathSegment.orEmpty()).substringAfterLast('/')
        val extension = fileName.substringAfterLast('.', "").lowercase()
        if (extension != "ttf" && extension != "otf") {
          complete { result.error("font_type_unsupported", "请选择 TTF 或 OTF 字体文件", null) }
          return@Thread
        }

        val stream = contentResolver.openInputStream(uri)
          ?: throw IOException("cannot open font document for reading")
        val bytes = stream.use { input ->
          val output = ByteArrayOutputStream()
          val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
          var count = input.read(buffer)
          while (count != -1) {
            if (count > maxBytes - output.size()) {
              return@use null
            }
            output.write(buffer, 0, count)
            count = input.read(buffer)
          }
          output.toByteArray()
        }
        if (bytes == null) {
          complete {
            result.error("font_too_large", "字体文件不能超过 ${maxBytes / (1024 * 1024)} MB", null)
          }
        } else {
          complete { result.success(mapOf("fileName" to fileName, "bytes" to bytes)) }
        }
      } catch (error: Exception) {
        complete { result.error("document_read_error", "无法读取字体文件", null) }
      }
    }.start()
  }

  private fun parseWidgetNavigation(intent: Intent?): Map<String, Any?>? {
    if (intent?.getBooleanExtra(
        WidgetNavigationPendingIntent.EXTRA_OPEN_TODAY,
        false,
      ) != true
    ) {
      return null
    }
    return mapOf(
      "date" to intent.getStringExtra(WidgetNavigationPendingIntent.EXTRA_DATE),
      "dayOffset" to
        intent.getIntExtra(
          WidgetNavigationPendingIntent.EXTRA_DAY_OFFSET,
          0,
        ),
      "eventName" to
        intent.getStringExtra(WidgetNavigationPendingIntent.EXTRA_EVENT_NAME),
      "eventId" to
        intent.getStringExtra(WidgetNavigationPendingIntent.EXTRA_EVENT_ID),
      "itemKind" to intent.getStringExtra(WidgetNavigationPendingIntent.EXTRA_ITEM_KIND),
      "examKey" to intent.getStringExtra(WidgetNavigationPendingIntent.EXTRA_EXAM_KEY),
    )
  }
}
