package com.dawndrizzle.wing.cqut.widgetbridge

import java.time.Instant
import java.util.UUID

/** Records native steps without inferring operation ownership from time proximity. */
class NativeDiagnosticPolicy(
  private val write: (Map<String, Any?>) -> Boolean,
  private val clock: () -> Long = System::currentTimeMillis,
) {
  private val operation = ThreadLocal<String?>()
  private val widgetStep = ThreadLocal<Pair<String?, Int?>>()
  var version: String = "unknown"
  fun currentOperationId(): String? = operation.get()
  fun <T> withWidgetStep(stepId: String?, attempt: Int?, action: () -> T): T {
    val previous = widgetStep.get()
    widgetStep.set(stepId to attempt)
    return try { action() } finally { widgetStep.set(previous) }
  }
  fun currentWidgetStep(): Pair<String?, Int?> = widgetStep.get() ?: (null to null)
  fun <T> withOperation(name: String, operationId: String? = null, action: () -> T): T {
    val previous = operation.get()
    operation.set(operationId?.takeIf { it.isNotBlank() } ?: previous ?: UUID.randomUUID().toString())
    return try { action() } catch (error: Exception) {
      record("error", "WidgetRefresh", "event=${name}_failed", error)
      throw error
    } finally { operation.set(previous) }
  }
  fun step(name: String, outcome: String, operationId: String? = operation.get(), reason: String? = null) {
    val event = linkedMapOf<String, Any?>(
      "v" to 6, "ts" to Instant.ofEpochMilli(clock()).toString(), "eventId" to UUID.randomUUID().toString(),
      "source" to "native", "level" to if (outcome == "failed") "error" else "info",
      "kind" to "step", "name" to name, "fields" to mapOf("outcome" to outcome, "reason" to reason, "branch" to true),
    )
    if (operationId != null) event["operationId"] = operationId
    widgetStep.get()?.let { (id, attempt) ->
      if (id != null) event["stepId"] = "$id.native"
      if (attempt != null) event["attempt"] = attempt
    }
    try { write(event) } catch (_: Exception) {}
  }
  fun record(level: String, module: String, message: String, error: Throwable? = null) {
    if (level == "debug") return
    val stage = Regex("event=([^\\s]+)").find(message)?.groupValues?.get(1) ?: "message"
    val event = linkedMapOf<String, Any?>(
      "v" to 6, "ts" to Instant.ofEpochMilli(clock()).toString(), "eventId" to UUID.randomUUID().toString(),
      "source" to "native", "level" to level, "kind" to if (error != null || level == "fatal") "exception" else "step",
      "name" to "$module.$stage", "fields" to mapOf("message" to DiagnosticJson.truncate(DiagnosticJson.redact(message), 2048)),
    )
    operation.get()?.let { event["operationId"] = it }
    if (error != null) {
      event["errorType"] = error.javaClass.simpleName
      event["stackTrace"] = DiagnosticJson.truncate(DiagnosticJson.redact(error.stackTraceToString()), 8192)
    }
    try { write(event) } catch (_: Exception) {}
  }
  fun flush() {}
  fun flushExpired() {}
  fun clear() {}
}
