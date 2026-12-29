package com.dawndrizzle.wing.cqut.widget

import com.dawndrizzle.wing.cqut.widgetbridge.NativeDiagnosticPolicy
import org.junit.Assert.*
import org.junit.Test

class WidgetNativeLogTest {
  @Test
  fun `normal widget refresh and failure are both persisted with operation context`() {
    val written = mutableListOf<Map<String, Any?>>()
    val policy = NativeDiagnosticPolicy({ written.add(it) }) { 1_000L }
    policy.withOperation("widget_refresh") {
      policy.record("info", "WidgetRefresh", "event=render_started widgets=2")
      assertEquals(1, written.size)
      assertEquals("info", written.single()["level"])
      assertEquals("WidgetRefresh.render_started", written.single()["name"])
      policy.record("error", "WidgetRefresh", "event=render_failed", IllegalStateException("launcher failed"))
    }
    assertEquals(2, written.size)
    assertTrue(written.last()["stackTrace"].toString().contains("IllegalStateException"))
    assertNotNull(written.first()["operationId"])
    assertEquals(written.first()["operationId"], written.last()["operationId"])
  }
}
