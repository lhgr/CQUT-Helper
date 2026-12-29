package com.dawndrizzle.wing.cqut.widgetbridge

import org.junit.Assert.*
import org.junit.Test
import java.nio.file.Files
import java.time.Instant

class DiagnosticFileStoreTest {
  private val start = Instant.parse("2026-10-08T12:00:00Z").toEpochMilli()
  private fun line(now: Long, index: Int, text: String = "失败".repeat(1900)) =
    DiagnosticJson.encode(mapOf("v" to 6, "ts" to Instant.ofEpochMilli(now).toString(), "eventId" to index.toString(), "message" to text))

  @Test fun `all sources share capacity and snapshots remain stable`() {
    val root = Files.createTempDirectory("diagnostic-capacity").toFile()
    try {
      val store = DiagnosticFileStore(root) { start }
      val batch = (0 until 1800).map { line(start, it, "课".repeat(4000)) }
      assertTrue(store.writeBatch("foreground", batch.take(900)))
      val snapshot = store.snapshotFiles()
      val before = snapshot.listFiles()!!.sumOf { it.length() }
      assertTrue(store.writeBatch("background", batch.drop(900)))
      assertTrue((store.stats()["bytes"] as Long) <= DiagnosticFileStore.TOTAL_BYTES)
      assertEquals(before, snapshot.listFiles()!!.sumOf { it.length() })
      assertTrue(store.snapshotLines().all { it.endsWith("}") })
      assertFalse(store.write("native", line(start, 1000, "字".repeat(6000))))
      snapshot.deleteRecursively()
    } finally { root.deleteRecursively() }
  }

  @Test fun `expired records are removed from mixed segments`() {
    val root = Files.createTempDirectory("diagnostic-retention").toFile()
    var now = start
    try {
      val store = DiagnosticFileStore(root) { now }
      assertTrue(store.write("native", line(now, 1, "fresh")))
      val file = root.listFiles()!!.single()
      file.appendText(line(now - DiagnosticFileStore.RETENTION_MILLIS - 1, 2, "expired") + "\n")
      // Restart rebuilds segment metadata from disk.
      val restart = DiagnosticFileStore(root) { now }
      restart.prune()
      assertEquals(1, restart.snapshotLines().size)
      now += DiagnosticFileStore.RETENTION_MILLIS + 1
      restart.prune()
      assertTrue(restart.snapshotLines().isEmpty())
    } finally { root.deleteRecursively() }
  }
}
