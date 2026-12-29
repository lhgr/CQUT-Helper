package com.dawndrizzle.wing.cqut.widget

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class WidgetAutoRefreshReceiver : BroadcastReceiver() {
  override fun onReceive(context: Context, intent: Intent) {
    com.dawndrizzle.wing.cqut.widgetbridge.CqutDiagnostics.withWidgetStep(
      intent.getStringExtra("diagnosticStepId"), intent.getIntExtra("diagnosticAttempt", 0).takeIf { it > 0 },
    ) {
      WidgetNativeLog.withOperation("widget_broadcast", intent.getStringExtra("diagnosticOperationId")) {
        try { receive(context, intent) } catch (error: RuntimeException) {
          com.dawndrizzle.wing.cqut.widgetbridge.CqutDiagnostics.step("widget.nativeFailed", "failed", reason = "render_submission_failed")
          throw error
        }
      }
    }
  }

  private fun receive(context: Context, intent: Intent) {
    val action = intent.action ?: return
    val receivedAt = System.currentTimeMillis()
    val scheduledAt = intent.getLongExtra(WidgetAutoRefreshScheduler.EXTRA_TRIGGER_AT, 0L)
    WidgetNativeLog.info(
      context,
      "event=broadcast_received action=$action at=$receivedAt scheduledAt=$scheduledAt " +
        "delayMs=${if (scheduledAt > 0L) receivedAt - scheduledAt else -1L}",
    )
    if (action == ACTION_APP_THEME_REFRESH) {
      WidgetThemeSyncDispatcher.dispatch(context, WidgetThemeTrigger.APP_THEME_CHANGED)
      return
    }
    if (action == ACTION_MANUAL_REFRESH_WATCHDOG) {
      ScheduleWidgetRefreshWork.handleWatchdog(
        context,
        intent.getStringExtra(EXTRA_REFRESH_ID).orEmpty(),
        intent.getStringExtra(EXTRA_ACCOUNT).orEmpty(),
      )
      return
    }
    if (!isDataRefreshAction(action)) return
    WidgetRefreshCoordinator.refreshAndRepair(
      context,
      "broadcast:$action",
      bootCompleted = action == Intent.ACTION_BOOT_COMPLETED,
    )
  }

  companion object {
    const val ACTION_APP_THEME_REFRESH =
      "com.dawndrizzle.wing.cqut.widget.APP_THEME_REFRESH"
    const val ACTION_EXACT_ALARM_PERMISSION_STATE_CHANGED =
      "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED"
    const val ACTION_MANUAL_REFRESH_WATCHDOG =
      "com.dawndrizzle.wing.cqut.widget.MANUAL_REFRESH_WATCHDOG"
    const val EXTRA_REFRESH_ID = "refresh_id"
    const val EXTRA_ACCOUNT = "account"

    internal fun isDataRefreshAction(action: String): Boolean {
      return action == WidgetAutoRefreshScheduler.ACTION_AUTO_REFRESH ||
        action == Intent.ACTION_TIME_CHANGED ||
        action == Intent.ACTION_TIMEZONE_CHANGED ||
        action == Intent.ACTION_BOOT_COMPLETED ||
        action == Intent.ACTION_MY_PACKAGE_REPLACED ||
        action == ACTION_EXACT_ALARM_PERMISSION_STATE_CHANGED
    }
  }
}
