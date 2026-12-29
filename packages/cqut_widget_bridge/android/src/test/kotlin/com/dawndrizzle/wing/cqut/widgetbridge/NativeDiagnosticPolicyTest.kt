package com.dawndrizzle.wing.cqut.widgetbridge

import org.junit.Assert.*
import org.junit.Test

class NativeDiagnosticPolicyTest {
  @Test fun `widget steps carry explicit operation and attempt without leaking scope`() {
    val events = mutableListOf<Map<String, Any?>>()
    val policy = NativeDiagnosticPolicy({ events.add(it) }) { 1000L }
    policy.withWidgetStep("refresh.widget", 2) {
      policy.withOperation("widget", "operation") { policy.step("widget.nativeSubmitted", "submitted") }
    }
    val event = events.single()
    assertEquals(6, event["v"])
    assertEquals("operation", event["operationId"])
    assertEquals("refresh.widget.native", event["stepId"])
    assertEquals(2, event["attempt"])
    assertNull(policy.currentOperationId())
    assertNull(policy.currentWidgetStep().first)
  }
  @Test fun `exception is recorded without changing the thrown value`() {
    val events = mutableListOf<Map<String, Any?>>()
    val policy = NativeDiagnosticPolicy({ events.add(it) }) { 1000L }
    val failure = IllegalStateException("token=secret")
    try { policy.withOperation("widget", "id") { throw failure }; fail("expected failure") }
    catch (error: IllegalStateException) { assertSame(failure, error) }
    assertEquals("exception", events.single()["kind"])
    assertFalse(events.single()["stackTrace"].toString().contains("token=secret"))
  }
}
