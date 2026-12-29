package com.dawndrizzle.wing.cqut.widgetbridge

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.IOException

/** Publishes a completed ZIP without retaining or deleting user exports. */
class DiagnosticExportStore(private val context: Context) {
  fun publish(path: String): String {
    val source = File(path)
    require(source.isFile && source.extension.equals("zip", true)) { "Invalid diagnostic ZIP" }
    val fileName = source.name
    val relative = "${Environment.DIRECTORY_DOWNLOADS}/CQUT-Helper/log/"
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
      val directory = File(context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: context.filesDir, "CQUT-Helper/log")
      if (!directory.exists() && !directory.mkdirs()) throw IOException("Cannot create export directory")
      return source.copyTo(File(directory, fileName), overwrite = false).absolutePath
    }
    val resolver = context.contentResolver
    val values = ContentValues().apply {
      put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
      put(MediaStore.MediaColumns.MIME_TYPE, "application/zip")
      put(MediaStore.MediaColumns.RELATIVE_PATH, relative)
      put(MediaStore.MediaColumns.IS_PENDING, 1)
    }
    val uri = resolver.insert(MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
      ?: throw IOException("Cannot create diagnostic export")
    try {
      resolver.openOutputStream(uri, "w")?.use { output -> source.inputStream().use { it.copyTo(output) } }
        ?: throw IOException("Cannot open diagnostic export")
      val published = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
      if (resolver.update(uri, published, null, null) <= 0) throw IOException("Cannot publish diagnostic export")
      val actualName = resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)?.use {
        if (it.moveToFirst()) it.getString(0) else null
      } ?: throw IOException("Cannot verify diagnostic export")
      return "/$relative$actualName"
    } catch (error: Exception) { try { resolver.delete(uri, null, null) } catch (_: Exception) {}; throw error }
  }
}
