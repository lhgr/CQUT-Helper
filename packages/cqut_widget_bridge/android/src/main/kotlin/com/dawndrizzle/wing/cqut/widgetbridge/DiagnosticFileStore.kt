package com.dawndrizzle.wing.cqut.widgetbridge

import java.io.File
import java.util.UUID
import java.time.Instant

/** One serialized, device-wide sequence of UTF-8 JSONL segments. */
class DiagnosticFileStore(private val directory: File, private val clock: () -> Long = System::currentTimeMillis) {
  companion object {
    const val FILE_BYTES = 256 * 1024
    const val EVENT_BYTES = 16 * 1024
    const val TOTAL_BYTES = 20L * 1024 * 1024
    const val RETENTION_MILLIS = 7L * 24 * 60 * 60 * 1000
    private val segment = Regex("segment-(\\d{20})\\.jsonl")
    private val legacy = Regex("(foreground|background|native)-[0-3]\\.jsonl")
    private val timePattern = Regex("\"(?:ts|timestamp)\"\\s*:\\s*\"([^\"]+)\"")
    fun timestamp(line: String): Long? = try {
      val match = timePattern.find(line)
      match?.groupValues?.get(1)?.let { value ->
        try { Instant.parse(value).toEpochMilli() } catch (_: Exception) {
          java.time.LocalDateTime.parse(value).atZone(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()
        }
      }
    } catch (_: Exception) { null }
  }
  private fun files(): List<File> = directory.listFiles()?.filter { it.isFile && segment.matches(it.name) }?.sortedBy { it.name } ?: emptyList()
  private var nextPrune = Long.MIN_VALUE
  private val earliest = mutableMapOf<File, Long>()
  @Synchronized fun write(source: String, line: String): Boolean = writeBatch(source, listOf(line))
  @Synchronized fun writeBatch(source: String, lines: List<String>): Boolean {
    if (source !in setOf("foreground", "background", "native")) return false
    val now = clock()
    val valid = lines.filter { val size = it.toByteArray(Charsets.UTF_8).size + 1; size <= EVENT_BYTES && !it.contains('\n') && (timestamp(it) ?: Long.MIN_VALUE) >= now - RETENTION_MILLIS }
    if (valid.size != lines.size) return false
    directory.mkdirs()
    if (now >= nextPrune) prune()
    val segments = files().toMutableList()
    var total = segments.sumOf { it.length() }
    var current = segments.lastOrNull()
    var size = current?.length() ?: 0L
    var lastId = current?.name?.let { segment.matchEntire(it)?.groupValues?.get(1)?.toLongOrNull() } ?: 0L
    val buffer = java.io.ByteArrayOutputStream()
    fun drain() {
      if (buffer.size() > 0) { current!!.appendBytes(buffer.toByteArray()); buffer.reset() }
    }
    for (line in valid) {
      val bytes = (line + "\n").toByteArray(Charsets.UTF_8)
      if (current == null || size + bytes.size > FILE_BYTES) {
        drain()
        lastId = maxOf(now * 1000, lastId + 1)
        current = File(directory, "segment-${lastId.toString().padStart(20, '0')}.jsonl")
        segments.add(current)
        size = 0
      }
      while (total + bytes.size > TOTAL_BYTES && segments.isNotEmpty() && segments.first() != current) {
        val old = segments.removeAt(0)
        val oldSize = old.length()
        if (old.delete()) total -= oldSize
      }
      buffer.write(bytes)
      val at = timestamp(line)!!
      earliest[current] = minOf(earliest[current] ?: Long.MAX_VALUE, at)
      size += bytes.size
      total += bytes.size
    }
    drain()
    return true
  }
  @Synchronized fun snapshotFiles(): File {
    prune()
    val target = File(directory.parentFile, "diagnostic-snapshots/${UUID.randomUUID()}")
    check(target.mkdirs()) { "Cannot create diagnostic snapshot" }
    try { for (file in files()) file.copyTo(File(target, file.name)); return target }
    catch (error: Exception) { target.deleteRecursively(); throw error }
  }
  @Synchronized fun snapshotLines(): List<String> {
    prune()
    return files().flatMap { it.readLines() }
  }
  @Synchronized fun stats(): Map<String, Any> = mapOf("bytes" to files().sumOf { it.length() }, "files" to files().size, "path" to directory.absolutePath)
  private fun legacyFiles(): List<File> = directory.listFiles()?.filter { it.isFile && legacy.matches(it.name) } ?: emptyList()
  @Synchronized fun clear(): Int = (files() + legacyFiles()).count { it.delete() }
  @Synchronized fun prune(): Int {
    val now = clock()
    val cutoff = now - RETENTION_MILLIS
    var deleted = 0
    val snapshots = File(directory.parentFile, "diagnostic-snapshots")
    snapshots.listFiles()?.filter { it.isDirectory && it.lastModified() < now - 24 * 60 * 60 * 1000L }
      ?.forEach { it.deleteRecursively() }
    for (file in legacyFiles()) if (file.lastModified() < cutoff && file.delete()) deleted++
    for (file in files()) {
      if ((earliest[file] ?: Long.MIN_VALUE) >= cutoff) continue
      val lines = file.readLines()
      val kept = lines.filter { (timestamp(it) ?: Long.MIN_VALUE) >= cutoff }
      earliest[file] = kept.minOfOrNull { timestamp(it)!! } ?: Long.MIN_VALUE
      if (kept.size == lines.size) continue
      if (kept.isEmpty()) { if (file.delete()) deleted++ }
      else file.writeText(kept.joinToString("\n", postfix = "\n"), Charsets.UTF_8)
    }
    var total = files().sumOf { it.length() }
    for (file in files()) { if (total <= TOTAL_BYTES) break; val size = file.length(); if (file.delete()) { total -= size; deleted++ } }
    nextPrune = now + 60_000
    return deleted
  }
}
/** Small JSON encoder independent of Android's mockable org.json classes. */
object DiagnosticJson {
  private val privateKey = Regex("(?i)^(password|passwd|token|authorization|cookie|secret|access_?token|refresh_?token|set-cookie)$")
  private val bodyKey = Regex("(?i)^(request_?body|response_?body|course_?data|timetable_?data)$")
  private fun sanitized(value: Any?): Any? = when (value) {
    is Map<*, *> -> value.entries.associate { entry ->
      val key = entry.key.toString()
      key to when { privateKey.matches(key) -> "[redacted]"; bodyKey.matches(key) -> "[omitted]"; else -> sanitized(entry.value) }
    }
    is Iterable<*> -> value.map { sanitized(it) }
    is String -> redact(value)
    else -> value
  }
  fun encode(value: Any?): String = when (value) {
    null -> "null"
    is String -> buildString {
      append('"')
      for (char in value) when (char) {
        '"' -> append("\\\""); '\\' -> append("\\\\"); '\n' -> append("\\n"); '\r' -> append("\\r"); '\t' -> append("\\t")
        else -> if (char.code < 32) append("\\u%04x".format(char.code)) else append(char)
      }
      append('"')
    }
    is Map<*, *> -> value.entries.joinToString(",", "{", "}") { encode(it.key.toString()) + ":" + encode(it.value) }
    is Iterable<*> -> value.joinToString(",", "[", "]") { encode(it) }
    is Number, is Boolean -> value.toString()
    else -> encode(value.toString())
  }

  fun truncate(value: String, limit: Int): String {
    if (value.toByteArray(Charsets.UTF_8).size <= limit) return value
    val suffix = " [truncated]"
    var low = 0
    var high = value.length
    while (low < high) {
      val middle = (low + high + 1) / 2
      if (value.substring(0, middle).toByteArray(Charsets.UTF_8).size + suffix.length <= limit) low = middle else high = middle - 1
    }
    if (low > 0 && Character.isHighSurrogate(value[low - 1])) low--
    return value.substring(0, low) + suffix
  }

  fun redact(value: String): String = value.replace(
    Regex("(?i)(password|passwd|token|authorization|cookie|secret|access_token|refresh_token)([\\s=:]+)([^\\s&,;]+)"), "$1$2[redacted]",
  ).replace(Regex("(?i)Bearer\\s+[^\\s,;]+"), "Bearer [redacted]")

  /** Reserve stack space before reducing breadcrumbs and optional fields. */
  fun bounded(event: Map<String, Any?>): String {
    val result = LinkedHashMap<String, Any?>()
    event.forEach { (key, value) -> result[key] = sanitized(value) }
    if (event["stackTrace"] != null) result["stackTrace"] = truncate(redact(event["stackTrace"].toString()), 8 * 1024)
    if (event["message"] != null) result["message"] = truncate(redact(event["message"].toString()), 2048)
    for (key in listOf("module", "stage", "errorType", "outcome", "sessionId", "operationId", "version")) {
      if (event[key] != null) result[key] = truncate(redact(event[key].toString()), 256)
    }
    var line = encode(result)
    val context = (result["context"] as? List<*>)?.toMutableList()
    while (line.toByteArray(Charsets.UTF_8).size + 1 > DiagnosticFileStore.EVENT_BYTES && !context.isNullOrEmpty()) {
      context.removeAt(0)
      result["context"] = context
      result["contextTruncated"] = true
      line = encode(result)
    }
    if (line.toByteArray(Charsets.UTF_8).size + 1 > DiagnosticFileStore.EVENT_BYTES) {
      result["fields"] = mapOf("truncated" to true)
      line = encode(result)
    }
    // JSON escaping can expand a stack substantially; reduce encoded size, not only raw bytes.
    while (line.toByteArray(Charsets.UTF_8).size + 1 > DiagnosticFileStore.EVENT_BYTES && result["stackTrace"].toString().length > 100) {
      result["stackTrace"] = truncate(result["stackTrace"].toString(), result["stackTrace"].toString().toByteArray(Charsets.UTF_8).size / 2)
      line = encode(result)
    }
    return line
  }
}
