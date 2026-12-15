package com.dawndrizzle.wing.cqut.widget

import android.content.Context
import android.content.SharedPreferences
import android.content.pm.ApplicationInfo
import android.text.format.DateUtils
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.security.MessageDigest
import java.util.Calendar
import java.util.Locale

object TodayWidgetData {
  enum class DayScheduleAvailability {
    COVERED,
    OUTSIDE_TEACHING_WEEK,
    MISSING_CACHE,
  }

  enum class RefreshPresentationState {
    NORMAL,
    NEEDS_SYNC,
    STALE,
    LOADING,
    FAILED,
    CREDENTIAL_INVALID,
  }

  internal enum class RefreshBoundaryKind {
    MIDNIGHT,
    COURSE,
    STALE,
  }

  internal data class RefreshTarget(
    val atMillis: Long,
    val kind: RefreshBoundaryKind,
  )

  data class RefreshPresentation(
    val state: RefreshPresentationState,
    val text: String,
    val manualRefreshAllowed: Boolean = false,
  ) {
    val usesRefreshAction: Boolean
      get() =
        manualRefreshAllowed && (state == RefreshPresentationState.NEEDS_SYNC ||
          state == RefreshPresentationState.STALE ||
          state == RefreshPresentationState.FAILED)

    val showsRefreshButton: Boolean
      get() = manualRefreshAllowed && state != RefreshPresentationState.CREDENTIAL_INVALID

    val renderSignature: String
      get() = "${state.name}:$manualRefreshAllowed:$text"

    val replacesDateMetadata: Boolean
      get() = state != RefreshPresentationState.NORMAL
  }

  data class Header(
    val scheduleName: String,
    val dateText: String,
    val weekText: String,
  )

  data class CourseItem(
    val eventId: String?,
    val courseKey: String,
    val name: String,
    val campus: String,
    val classroom: String,
    val teacher: String,
    val periods: String,
    val colorIndex: Int,
    val sortOrder: Int,
    val startTime: String = "",
    val endTime: String = "",
    val startMinuteOfDay: Int? = null,
    val kind: String = "course",
    val examKey: String? = null,
    val startAtMillis: Long? = null,
    val endAtMillis: Long? = null,
    val isOngoingExam: Boolean = false,
  )

  internal data class ExamItem(
    val key: String,
    val name: String,
    val timeText: String,
    val campus: String,
    val building: String,
    val room: String,
    val startAtMillis: Long,
    val endAtMillis: Long,
  )

  private fun loadExams(context: Context): List<ExamItem> {
    val snapshot = WidgetRenderSnapshot.current.get()
    snapshot?.exams?.let { return it }
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val account = prefs.getString("${FLUTTER_PREFIX}account", null)?.trim().orEmpty()
    val raw = loadExamCache(prefs, account)
    snapshot?.examCacheRaw = raw
    val result = parseExams(raw)
    snapshot?.exams = result
    return result
  }

  private fun loadExamCache(prefs: SharedPreferences, account: String): String? {
    if (account.isEmpty() || !isQueryEnabled(prefs, KEY_EXAM_QUERY_ENABLED)) return null
    return prefs.getString("${FLUTTER_PREFIX}exam_cache_v1_$account", null)
  }

  internal fun parseExams(raw: String?): List<ExamItem> {
    if (raw.isNullOrBlank()) return emptyList()
    return try {
      val root = JSONObject(raw)
      if (!root.optBoolean("exams_complete", false)) return emptyList()
      val rows = root.optJSONArray("exams") ?: return emptyList()
      (0 until rows.length()).mapNotNull { index ->
        val row = rows.optJSONObject(index) ?: return@mapNotNull null
        val key = row.optString("key", "").takeIf { it.isNotBlank() } ?: return@mapNotNull null
        val start = parseIso8601Millis(row.optString("start_at", "")) ?: return@mapNotNull null
        val end = parseIso8601Millis(row.optString("end_at", "")) ?: return@mapNotNull null
        if (end <= start) return@mapNotNull null
        ExamItem(key, row.optString("course_name", "考试"), row.optString("time_text", ""),
          row.optString("campus", ""), row.optString("building", ""), row.optString("room", ""), start, end)
      }
    } catch (_: Exception) { emptyList() }
  }

  private fun dateForExam(exam: ExamItem): String =
    widgetDateFormat("yyyy-MM-dd").format(java.util.Date(exam.startAtMillis))

  internal fun mergeArrangements(
    courses: List<CourseItem>,
    exams: List<ExamItem>,
    date: String,
    nowMillis: Long = WidgetRenderSnapshot.nowMillis(),
  ): List<CourseItem> {
    val dayStart = widgetDateFormat("yyyy-MM-dd").parse(date)?.time ?: return courses
    val dayEnd = widgetCalendar(dayStart).apply { add(Calendar.DAY_OF_YEAR, 1) }.timeInMillis
    val examRows = exams.filter {
      it.startAtMillis < dayEnd && it.endAtMillis > dayStart && it.endAtMillis > nowMillis
    }.map { exam ->
      val ongoing = exam.startAtMillis <= nowMillis && nowMillis < exam.endAtMillis
      val start = widgetDateFormat("HH:mm").format(java.util.Date(exam.startAtMillis))
      val end = widgetDateFormat("HH:mm").format(java.util.Date(exam.endAtMillis))
      CourseItem(null, "exam:${exam.key}", exam.name, exam.campus,
        listOf(exam.building, exam.room).filter { it.isNotBlank() }.distinct().joinToString(" · "),
        "", "${if (ongoing) "考试中" else "考试"} · $start–$end", fallbackColorIndex(exam.name),
        0, start, end, ((exam.startAtMillis - dayStart) / 60000).toInt(), "exam", exam.key,
        exam.startAtMillis, exam.endAtMillis, ongoing)
    }
    return (courses + examRows).sortedWith(
      compareBy<CourseItem> { it.startMinuteOfDay ?: Int.MAX_VALUE }
        .thenBy { it.sortOrder }.thenBy { it.periods },
    )
  }

  internal fun nextExamBoundary(exams: List<ExamItem>, nowMillis: Long): Long? =
    exams.flatMap { listOf(it.startAtMillis, it.endAtMillis) }.filter { it > nowMillis }.minOrNull()

  internal data class CourseDay(
    val date: String,
    val dayOffset: Int,
    val courses: List<CourseItem>,
    val hadCourses: Boolean = courses.isNotEmpty(),
  ) {
    fun navigationExtras(item: CourseItem): Map<String, Any> =
      WidgetNavigationPendingIntent.navigationExtras(
        dayOffset, date, eventName = item.name, eventId = item.eventId,
        itemKind = item.kind, examKey = item.examKey,
      )
  }

  internal data class ScheduleDayMarker(
    val weekDate: String,
    val markedToday: Boolean,
  )

  internal class CalendarProjection(
    val hasDays: Boolean,
    private val daysByDate: Map<String, JSONObject>,
  ) {
    // These JSON objects are owned by the render snapshot and only read by the
    // private projection loaders, so no mutable JSON escapes to public callers.
    fun day(date: String): JSONObject? = daysByDate[date]
  }

  private data class ParsedScheduleDate(
    val year: Int?,
    val month: Int,
    val day: Int,
  )

  private const val PREFS_NAME = "FlutterSharedPreferences"
  private const val FLUTTER_PREFIX = "flutter."
  internal const val WIDGET_TIME_ZONE_ID = "Asia/Shanghai"
  private val WIDGET_TIME_ZONE = java.util.TimeZone.getTimeZone(WIDGET_TIME_ZONE_ID)
  private const val KEY_WIDGET_WEEK_PREFIX = "${FLUTTER_PREFIX}schedule_widget_week_"
  private const val KEY_WIDGET_TERM_PREFIX = "${FLUTTER_PREFIX}schedule_widget_term_"
  private const val KEY_WIDGET_CALENDAR_PROJECTION_PREFIX =
    "${FLUTTER_PREFIX}schedule_widget_calendar_projection_v1_"
  private const val KEY_LAST_WEEK_PREFIX = "${FLUTTER_PREFIX}schedule_last_week_"
  private const val KEY_LAST_TERM_PREFIX = "${FLUTTER_PREFIX}schedule_last_term_"
  private const val KEY_TIME_INFO_CACHE = "${FLUTTER_PREFIX}schedule_time_info_cache_v1"
  private const val KEY_COURSE_COLOR_MAP_PREFIX = "${FLUTTER_PREFIX}schedule_course_color_map_v1_"
  private const val KEY_BACKGROUND_POLLING_ENABLED =
    "${FLUTTER_PREFIX}schedule_background_polling_enabled"
  private const val KEY_EXAM_QUERY_ENABLED = "${FLUTTER_PREFIX}schedule_exam_query_enabled"
  private const val KEY_QUERY_CONSENT_VERSION = "${FLUTTER_PREFIX}schedule_notice_privacy_consent_version"
  // Matches ScheduleSettingsManager.currentNoticePrivacyConsentVersion.
  private const val QUERY_CONSENT_VERSION = 3L
  private const val KEY_LAST_SUCCESSFUL_REFRESH_AT_PREFIX =
    "${FLUTTER_PREFIX}schedule_last_successful_refresh_at_"
  private const val KEY_WIDGET_REFRESH_STATE_PREFIX =
    "${FLUTTER_PREFIX}schedule_widget_refresh_state_"
  private const val KEY_WIDGET_REFRESH_FAILURE_PREFIX =
    "${FLUTTER_PREFIX}schedule_widget_refresh_failure_"
  private const val MILLIS_PER_DAY = 24L * 60 * 60 * 1000
  private const val ANONYMOUS_SCOPE = "anonymous"
  private fun widgetCalendar(
    timeInMillis: Long = WidgetRenderSnapshot.nowMillis(),
  ): Calendar =
    Calendar.getInstance(WIDGET_TIME_ZONE).apply {
      this.timeInMillis = timeInMillis
    }

  private fun widgetDateFormat(pattern: String): SimpleDateFormat =
    SimpleDateFormat(pattern, Locale.CHINA).apply {
      timeZone = WIDGET_TIME_ZONE
    }

  internal fun dateForDayOffset(
    dayOffset: Int,
    nowMillis: Long = WidgetRenderSnapshot.nowMillis(),
  ): String = widgetDateFormat("yyyy-MM-dd").format(
    widgetCalendar(nowMillis).apply { add(Calendar.DAY_OF_YEAR, dayOffset) }.time,
  )

  internal fun loadCourseDay(context: Context, dayOffset: Int): CourseDay =
    WidgetRenderSnapshot.withSnapshot {
      val day = courseDayFor(dayOffset, loadUnfilteredCourses(context, dayOffset))
      day.copy(courses = mergeArrangements(day.courses, loadExams(context), day.date),
        hadCourses = day.hadCourses || loadExams(context).any { dateForExam(it) == day.date })
    }

  internal fun courseDayFor(
    dayOffset: Int,
    courses: List<CourseItem>,
    nowMillis: Long = WidgetRenderSnapshot.nowMillis(),
  ): CourseDay = CourseDay(
    dateForDayOffset(dayOffset, nowMillis), dayOffset,
    filterStartedCourses(courses, currentMinuteOfDay(widgetCalendar(nowMillis)), dayOffset),
    hadCourses = courses.isNotEmpty(),
  )

  fun loadHeader(context: Context): Header {
    return loadHeaderByDayOffset(context, 0)
  }

  fun loadHeaderByDayOffset(context: Context, dayOffset: Int): Header {
    val dateFormat = widgetDateFormat("M.d")
    val targetCal = widgetCalendar().apply { add(Calendar.DAY_OF_YEAR, dayOffset) }
    val targetWeekDay = toMondayBasedWeekday(targetCal)

    val defaultDateText = dateFormat.format(targetCal.time)
    val defaultWeekText = "周${toChineseWeekday(targetWeekDay)}"

    val projectedDay = loadProjectedDay(context, targetCal)
    val projectedKind = projectedDay?.optString("kind", "")
    val projectedLabel = projectedDay?.optString("label", "").orEmpty()
    val displayWeekText = when (projectedKind) {
      "holiday" -> if (projectedLabel.isBlank()) "休" else "休 · $projectedLabel"
      "teaching_day" -> "调·$defaultWeekText"
      else -> defaultWeekText
    }
    return Header(
      scheduleName = "课表",
      dateText = defaultDateText,
      weekText = displayWeekText,
    )
  }

  fun loadWeekCountText(context: Context, dayOffset: Int = 0): String {
    val targetDate = widgetCalendar().apply { add(Calendar.DAY_OF_YEAR, dayOffset) }
    val day = loadProjectedDay(context, targetDate)
    val week = day?.optString("source_week_num", "")
      ?.takeIf { it.isNotBlank() }
      ?: loadScheduleJsonObjectForDate(context, targetDate)?.optString("weekNum", "")
      ?: ""
    if (week.isBlank()) return ""
    return "第${week}周"
  }

  fun loadRefreshPresentation(
    context: Context,
    appWidgetId: Int = android.appwidget.AppWidgetManager.INVALID_APPWIDGET_ID,
    requiredDayOffsets: IntArray? = null,
  ): RefreshPresentation {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val account = prefs.getString("${FLUTTER_PREFIX}account", null)?.trim().orEmpty()
    val lastSuccessfulAt = if (account.isEmpty()) {
      null
    } else {
      prefs.getString("$KEY_LAST_SUCCESSFUL_REFRESH_AT_PREFIX$account", null)
        ?.let(::parseIso8601Millis) ?: migrateLegacyRefreshAt(context, prefs, account)
    }
    return applyRefreshPolicy(
      loadRawRefreshPresentation(context, appWidgetId, requiredDayOffsets),
      isNoticePollingEnabled(context),
      lastSuccessfulAt,
      WidgetRenderSnapshot.nowMillis(),
      WidgetInstanceConfigStore.load(context, appWidgetId).refreshSuggestionDays,
    )
  }

  fun isNoticePollingEnabled(context: Context): Boolean =
    isQueryEnabled(
      context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE),
      KEY_BACKGROUND_POLLING_ENABLED,
    )

  private fun isQueryEnabled(prefs: SharedPreferences, featureKey: String): Boolean =
    prefs.getBoolean(featureKey, false) &&
      prefs.getLong(KEY_QUERY_CONSENT_VERSION, 0) == QUERY_CONSENT_VERSION

  internal fun applyRefreshPolicy(
    presentation: RefreshPresentation,
    pollingEnabled: Boolean,
    lastSuccessfulAt: Long?,
    nowMillis: Long,
    suggestionDays: Int,
  ): RefreshPresentation {
    val allowed = !pollingEnabled && lastSuccessfulAt != null &&
      isRefreshStale(lastSuccessfulAt, nowMillis, suggestionDays)
    val text = when {
      presentation.state == RefreshPresentationState.NORMAL && pollingEnabled -> ""
      !allowed && presentation.state == RefreshPresentationState.NEEDS_SYNC ->
        "课表尚未同步，请打开应用"
      !allowed && presentation.state == RefreshPresentationState.FAILED ->
        "更新失败，请打开应用"
      presentation.state == RefreshPresentationState.STALE -> "课表可能已过期"
      else -> presentation.text
    }
    return presentation.copy(text = text, manualRefreshAllowed = allowed)
  }

  private fun loadRawRefreshPresentation(
    context: Context,
    appWidgetId: Int,
    requiredDayOffsets: IntArray?,
  ): RefreshPresentation {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val account =
      prefs.getString("${FLUTTER_PREFIX}account", null)?.trim().orEmpty()
    if (account.isEmpty()) {
      return RefreshPresentation(
        RefreshPresentationState.CREDENTIAL_INVALID,
        "请打开应用登录",
      )
    }

    val refreshState =
      prefs.getString("$KEY_WIDGET_REFRESH_STATE_PREFIX$account", "idle")
    val failure =
      prefs.getString("$KEY_WIDGET_REFRESH_FAILURE_PREFIX$account", null)
    if (refreshState == "loading") {
      return RefreshPresentation(
        RefreshPresentationState.LOADING,
        "正在更新课表…",
      )
    }
    if (refreshState == "failed") {
      return if (failure == "credentialInvalid") {
        RefreshPresentation(
          RefreshPresentationState.CREDENTIAL_INVALID,
          "登录已失效，请打开应用",
        )
      } else {
        RefreshPresentation(
          RefreshPresentationState.FAILED,
          "更新失败，点右上角重试",
        )
      }
    }

    val offsets =
      requiredDayOffsets
        ?: intArrayOf(
          if (appWidgetId == android.appwidget.AppWidgetManager.INVALID_APPWIDGET_ID) {
            0
          } else {
            WidgetInstanceConfigStore.load(context, appWidgetId).dayOffset
          },
        )
    val hasCoveredRequiredDate =
      offsets.any { dayOffset ->
        val targetDate = widgetCalendar().apply { add(Calendar.DAY_OF_YEAR, dayOffset) }
        loadProjectedDay(context, targetDate) != null ||
          loadScheduleJsonObjectForDate(context, targetDate) != null
      }
    val projection = loadCalendarProjection(context)
    val hasAnyScheduleCache =
      projection?.hasDays == true ||
        loadScheduleJsonObjects(context).isNotEmpty()
    val isDebuggable =
      context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
    val lastSuccessfulAt =
      prefs
        .getString("$KEY_LAST_SUCCESSFUL_REFRESH_AT_PREFIX$account", null)
        ?.let(::parseIso8601Millis)
        ?: migrateLegacyRefreshAt(context, prefs, account)
    val pollingEnabled = isQueryEnabled(prefs, KEY_BACKGROUND_POLLING_ENABLED)
    val presentation = idleRefreshPresentation(
      hasCoveredRequiredDate = hasCoveredRequiredDate,
      hasAnyScheduleCache = hasAnyScheduleCache,
      isDebuggable = isDebuggable,
      pollingEnabled = pollingEnabled,
      lastSuccessfulAt = lastSuccessfulAt,
      nowMillis = WidgetRenderSnapshot.nowMillis(),
      suggestionDays = WidgetInstanceConfigStore.load(context, appWidgetId).refreshSuggestionDays,
    )
    val refreshAgeMillis =
      lastSuccessfulAt?.let { (WidgetRenderSnapshot.nowMillis() - it).coerceAtLeast(0L) }
    WidgetNativeLog.debug(
      context,
      "offsets=${offsets.joinToString()} covered=$hasCoveredRequiredDate " +
      "projection=${projection != null} polling=$pollingEnabled " +
        "refreshAgeMs=${refreshAgeMillis ?: -1L} state=${presentation.state}",
      tag = "WidgetScheduleState",
    )
    return presentation
  }

  internal fun idleRefreshPresentation(
    hasCoveredRequiredDate: Boolean,
    hasAnyScheduleCache: Boolean,
    isDebuggable: Boolean,
    pollingEnabled: Boolean,
    lastSuccessfulAt: Long?,
    nowMillis: Long,
    suggestionDays: Int,
  ): RefreshPresentation {
    if (!hasCoveredRequiredDate) {
      if (!hasAnyScheduleCache) {
        return RefreshPresentation(
          RefreshPresentationState.NEEDS_SYNC,
          "课表尚未同步，点右上角刷新",
        )
      }
      val cacheWasVerifiedRecently =
        lastSuccessfulAt != null &&
          !isRefreshStale(lastSuccessfulAt, nowMillis, suggestionDays)
      if (!cacheWasVerifiedRecently) {
        return RefreshPresentation(
          RefreshPresentationState.STALE,
          "课表可能已过期，点右上角刷新",
        )
      }
      // A recent response does not prove that an uncovered date is a holiday.
      // The day-level empty state explicitly describes the missing coverage.
    }

    if (lastSuccessfulAt != null &&
      isRefreshStale(lastSuccessfulAt, nowMillis, suggestionDays)
    ) {
      return RefreshPresentation(
        RefreshPresentationState.STALE,
        "课表可能已过期",
      )
    }

    // A matching, parseable cache is already synchronized data. Background
    // polling is optional, so the absence of its success timestamp must not
    // turn a populated widget into a permanent "not synchronized" state.
    return RefreshPresentation(
      RefreshPresentationState.NORMAL,
      if (pollingEnabled) "" else
        lastSuccessfulAt?.let { "同步于${formatLastUpdated(it, nowMillis)}" }.orEmpty(),
    )
  }

  internal fun parseIso8601Millis(raw: String): Long? = try {
    val hasOffset = raw.endsWith("Z") || Regex("""[+-]\d{2}:\d{2}$""").containsMatchIn(raw)
    if (hasOffset) java.time.OffsetDateTime.parse(raw).toInstant().toEpochMilli()
    else java.time.LocalDateTime.parse(raw)
      .atZone(java.time.ZoneId.of(WIDGET_TIME_ZONE_ID)).toInstant().toEpochMilli()
  } catch (_: Exception) { null }
  private fun migrateLegacyRefreshAt(
    context: Context,
    prefs: android.content.SharedPreferences,
    account: String,
  ): Long? {
    val schedule = loadScheduleJsonObject(context) ?: return null
    if (!schedule.has("weekDayList") && !schedule.has("eventList")) return null

    val term =
      prefs.getString("$KEY_WIDGET_TERM_PREFIX$account", null)?.takeIf { it.isNotBlank() }
        ?: prefs.getString("$KEY_LAST_TERM_PREFIX$account", null)?.takeIf { it.isNotBlank() }
        ?: return null
    val week =
      prefs.getString("$KEY_WIDGET_WEEK_PREFIX$account", null)?.takeIf { it.isNotBlank() }
        ?: prefs.getString("$KEY_LAST_WEEK_PREFIX$account", null)?.takeIf { it.isNotBlank() }
        ?: return null

    val legacyFetchAt =
      try {
        prefs.getLong("${FLUTTER_PREFIX}schedule_fetch_at_${account}_${term}_$week", 0L)
      } catch (_: ClassCastException) {
        0L
      }
    val backgroundPollAt =
      prefs
        .getString("${FLUTTER_PREFIX}schedule_background_poll_last_success_at", null)
        ?.let(::parseIso8601Millis)
        ?: 0L
    val migratedAt =
      maxOf(legacyFetchAt, backgroundPollAt).takeIf { it > 0L }
        ?: if (scheduleContainsSystemDate(schedule)) {
          WidgetRenderSnapshot.nowMillis()
        } else {
          return null
        }
    val migratedText =
      SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
        .apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
        .format(java.util.Date(migratedAt))
    prefs
      .edit()
      .putString("$KEY_LAST_SUCCESSFUL_REFRESH_AT_PREFIX$account", migratedText)
      .apply()
    return migratedAt
  }

  internal fun formatLastUpdated(
    timestamp: Long,
    nowMillis: Long = WidgetRenderSnapshot.nowMillis(),
  ): String {
    val now = widgetCalendar(nowMillis)
    val at = widgetCalendar(timestamp)
    if (isSameCalendarDate(now, at)) {
      return widgetDateFormat("HH:mm").format(at.time)
    }
    return "${calendarDayDistance(now, at)}天前"
  }

  internal fun isRefreshStale(
    lastSuccessfulAt: Long,
    nowMillis: Long,
    suggestionDays: Int,
  ): Boolean {
    val normalizedDays = WidgetInstanceConfigStore.normalizeRefreshSuggestionDays(suggestionDays)
    return nowMillis - lastSuccessfulAt >= normalizedDays.toLong() * MILLIS_PER_DAY
  }

  private fun calendarDayDistance(
    now: Calendar,
    at: Calendar,
  ): Long {
    fun localDateAsUtcMillis(calendar: Calendar): Long =
      Calendar.getInstance(java.util.TimeZone.getTimeZone("UTC")).run {
        clear()
        set(
          calendar.get(Calendar.YEAR),
          calendar.get(Calendar.MONTH),
          calendar.get(Calendar.DAY_OF_MONTH),
        )
        timeInMillis
      }
    return ((localDateAsUtcMillis(now) - localDateAsUtcMillis(at)) / MILLIS_PER_DAY)
      .coerceAtLeast(0L)
  }

  fun loadCoursesByDayOffset(context: Context, dayOffset: Int): List<CourseItem> =
    loadCourseDay(context, dayOffset).courses

  private fun loadUnfilteredCourses(context: Context, dayOffset: Int): List<CourseItem> {
    val targetDate =
      widgetCalendar().apply {
        add(Calendar.DAY_OF_YEAR, dayOffset)
      }
    val projectedDay = loadProjectedDay(context, targetDate)
    return if (projectedDay == null) {
      // Keep existing users' basic widget usable while the first projection
      // is being built or after its optional cache has been cleared.
      val targetData = loadScheduleJsonObjectForDate(context, targetDate)
        ?: return emptyList()
      loadCoursesByWeekdayFromSchedule(
        context,
        targetData,
        toMondayBasedWeekday(targetDate).coerceIn(1, 7).toString(),
      )
    } else {
      if (projectedDay.optString("kind", "") == "holiday") return emptyList()
      loadCoursesFromEvents(context, projectedDay.optJSONArray("events"))
    }
  }

  internal fun loadVisibleCoursesFingerprint(
    context: Context,
    dayOffsets: IntArray,
  ): String {
    val coursesByOffset =
      dayOffsets
        .asSequence()
        .distinct()
        .sorted()
        .map { dayOffset -> dayOffset to loadCoursesByDayOffset(context, dayOffset) }
        .toList()
    return visibleCoursesFingerprint(coursesByOffset)
  }

  internal fun visibleCoursesFingerprint(
    coursesByOffset: List<Pair<Int, List<CourseItem>>>,
  ): String {
    val payload =
      coursesByOffset.joinToString("\u0002") { (dayOffset, courses) ->
        val coursePayload =
          courses.joinToString("\u0001") { course ->
            listOf(
              course.eventId.orEmpty(),
              course.courseKey,
              course.name,
              course.campus,
              course.classroom,
              course.teacher,
              course.periods,
              course.colorIndex.toString(),
              course.sortOrder.toString(),
              course.startTime,
              course.endTime,
              course.startMinuteOfDay?.toString().orEmpty(),
              course.kind,
              course.examKey.orEmpty(),
              course.startAtMillis?.toString().orEmpty(),
              course.endAtMillis?.toString().orEmpty(),
            ).joinToString("\u0000")
          }
        "$dayOffset\u0003$coursePayload"
      }
    return sha256Hex(payload)
  }

  fun loadEmptyStateText(context: Context, dayOffset: Int): String {
    WidgetRenderSnapshot.withSnapshot {
      val targetDate = widgetCalendar().apply { add(Calendar.DAY_OF_YEAR, dayOffset) }
      val projectedDay = loadProjectedDay(context, targetDate)
      if (projectedDay?.optString("kind", "") == "missing_source") {
        return "补课课表加载失败"
      }
      if (projectedDay?.optString("kind", "") == "holiday") {
        val label = projectedDay.optString("label", "").trim()
        return if (label.isBlank()) "放假" else "放假 · $label"
      }
      val availability = loadDayScheduleAvailability(context, dayOffset)
      val hadCourses = dayOffset == 0 && loadCourseDay(context, 0).hadCourses
      val base = emptyStateTextFor(availability, dayOffset, hadCourses)
      return if (projectedDay?.optString("kind", "") == "teaching_day" &&
        projectedDay.optString("label", "").isNotBlank()
      ) {
        "${projectedDay.optString("label")} · $base"
      } else {
        base
      }
    }
  }

  internal fun emptyStateTextFor(
    availability: DayScheduleAvailability,
    dayOffset: Int = 0,
    hadCourses: Boolean = false,
  ): String {
    return when (availability) {
      DayScheduleAvailability.COVERED -> when {
        dayOffset != 0 -> "明天没有课程"
        hadCourses -> "今日无待上课程"
        else -> "今天没有课程"
      }
      DayScheduleAvailability.OUTSIDE_TEACHING_WEEK -> "该日期课表未获取"
      DayScheduleAvailability.MISSING_CACHE -> "课表尚未同步"
    }
  }

  private fun loadDayScheduleAvailability(
    context: Context,
    dayOffset: Int,
  ): DayScheduleAvailability {
    val targetDate =
      widgetCalendar().apply {
        add(Calendar.DAY_OF_YEAR, dayOffset)
      }
    if (loadProjectedDay(context, targetDate) != null ||
      loadScheduleJsonObjectForDate(context, targetDate) != null
    ) {
      return DayScheduleAvailability.COVERED
    }
    return if (loadCalendarProjection(context) == null) {
      DayScheduleAvailability.MISSING_CACHE
    } else {
      DayScheduleAvailability.OUTSIDE_TEACHING_WEEK
    }
  }

  fun nextRefreshAtMillis(
    context: Context,
    nowMillis: Long = WidgetRenderSnapshot.nowMillis(),
  ): Long? = nextRefreshTarget(context, nowMillis)?.atMillis

  internal fun nextRefreshTarget(
    context: Context,
    nowMillis: Long = WidgetRenderSnapshot.nowMillis(),
  ): RefreshTarget? {
    WidgetRenderSnapshot.withSnapshot(nowMillis) {
      val candidates = mutableListOf<RefreshTarget>()
      nextExamBoundary(loadExams(context), nowMillis)
        ?.let { candidates.add(RefreshTarget(it, RefreshBoundaryKind.COURSE)) }
      candidates.add(
        RefreshTarget(nextDayRefreshAtMillis(nowMillis), RefreshBoundaryKind.MIDNIGHT),
      )
      val nextCourseBoundary = nextCourseBoundaryAtMillisToday(context, nowMillis)
      if (nextCourseBoundary != null) {
        candidates.add(RefreshTarget(nextCourseBoundary, RefreshBoundaryKind.COURSE))
      }
      val nextStaleBoundary = nextStalePresentationAtMillis(context, nowMillis)
      if (nextStaleBoundary != null) {
        candidates.add(RefreshTarget(nextStaleBoundary, RefreshBoundaryKind.STALE))
      }
      return candidates.filter { it.atMillis > nowMillis }.minByOrNull { it.atMillis }
    }
  }

  private fun nextStalePresentationAtMillis(
    context: Context,
    nowMillis: Long,
  ): Long? {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val account = prefs.getString("${FLUTTER_PREFIX}account", null)?.trim().orEmpty()
    if (account.isEmpty()) return null
    val lastSuccessfulAt =
      prefs
        .getString("$KEY_LAST_SUCCESSFUL_REFRESH_AT_PREFIX$account", null)
        ?.let(::parseIso8601Millis)
        ?: migrateLegacyRefreshAt(context, prefs, account)
        ?: return null
    val candidates =
      WidgetRefreshCoordinator.activeWidgetIds(context).map { appWidgetId ->
        staleRefreshAtMillis(
          lastSuccessfulAt,
          WidgetInstanceConfigStore.load(context, appWidgetId).refreshSuggestionDays,
        )
      }
    return earliestFutureRefreshAtMillis(nowMillis, candidates)
  }

  internal fun staleRefreshAtMillis(
    lastSuccessfulAt: Long,
    suggestionDays: Int,
  ): Long {
    val normalizedDays = WidgetInstanceConfigStore.normalizeRefreshSuggestionDays(suggestionDays)
    return lastSuccessfulAt + normalizedDays.toLong() * MILLIS_PER_DAY
  }

  internal fun earliestFutureRefreshAtMillis(
    nowMillis: Long,
    candidates: Iterable<Long>,
  ): Long? = candidates.filter { it > nowMillis }.minOrNull()

  private fun scheduleContainsSystemDate(data: JSONObject): Boolean {
    return scheduleContainsDate(data, widgetCalendar())
  }

  private fun scheduleContainsDate(data: JSONObject, targetDate: Calendar): Boolean {
    val weekDayList = data.optJSONArray("weekDayList")
    if (weekDayList == null || weekDayList.length() == 0) {
      return false
    }
    val markers = ArrayList<ScheduleDayMarker>(weekDayList.length())
    for (i in 0 until weekDayList.length()) {
      val d = weekDayList.optJSONObject(i) ?: continue
      markers.add(
        ScheduleDayMarker(
          weekDate = d.optString("weekDate", ""),
          markedToday = d.optBoolean("today", false),
        ),
      )
    }
    return scheduleDayMarkersContainDate(
      markers,
      targetDate = targetDate,
    )
  }

  internal fun scheduleDayMarkersContainDate(
    markers: List<ScheduleDayMarker>,
    targetDate: Calendar,
  ): Boolean {
    val targetDay =
      createScheduleCalendar(
        targetDate.get(Calendar.YEAR),
        targetDate.get(Calendar.MONTH) + 1,
        targetDate.get(Calendar.DAY_OF_MONTH),
      ) ?: return false
    var firstDayMillis: Long? = null
    var lastDayMillis: Long? = null
    for (marker in markers) {
      val parsed = extractScheduleDate(marker.weekDate) ?: continue
      val parsedDay = resolveScheduleDate(parsed, targetDate) ?: continue
      val millis = parsedDay.timeInMillis
      if (firstDayMillis == null || millis < firstDayMillis!!) firstDayMillis = millis
      if (lastDayMillis == null || millis > lastDayMillis!!) lastDayMillis = millis
    }
    // The backend's `today` bit belongs to the fetch instant and can remain
    // stale in a cached week. Only a parseable range containing the target is
    // authoritative, matching ScheduleDate.dataCoversDate on the Dart side.
    val first = firstDayMillis ?: return false
    val last = lastDayMillis ?: return false
    return targetDay.timeInMillis in first..last
  }

  private fun loadScheduleJsonObjectForDate(
    context: Context,
    targetDate: Calendar,
  ): JSONObject? {
    return loadScheduleJsonObjects(context).firstOrNull { scheduleContainsDate(it, targetDate) }
  }

  /** Returns the Flutter-resolved calendar projection for the signed-in user. */
  private fun loadCalendarProjection(context: Context): CalendarProjection? {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val account = prefs.getString("${FLUTTER_PREFIX}account", null)?.trim()
      ?.takeIf { it.isNotEmpty() } ?: return null
    val raw = prefs.getString("$KEY_WIDGET_CALENDAR_PROJECTION_PREFIX$account", null)
      ?.takeIf { it.isNotBlank() } ?: return null
    val snapshot = WidgetRenderSnapshot.current.get()
    return if (snapshot == null) {
      parseCalendarProjection(raw)
    } else {
      snapshot.loadCalendarProjection(raw) { parseCalendarProjection(raw) }
    }
  }

  private fun parseCalendarProjection(raw: String): CalendarProjection? {
    return try {
      val days = JSONObject(raw).optJSONArray("days")
      val daysByDate = HashMap<String, JSONObject>()
      if (days != null) {
        for (index in 0 until days.length()) {
          val day = days.optJSONObject(index) ?: continue
          // Preserve the first match used by the previous linear lookup.
          daysByDate.putIfAbsent(day.optString("date", ""), day)
        }
      }
      CalendarProjection(days != null && days.length() > 0, daysByDate)
    } catch (_: Exception) {
      null
    }
  }

  private fun loadProjectedDay(context: Context, targetDate: Calendar): JSONObject? {
    return loadCalendarProjection(context)?.day(widgetDateKey(targetDate))
  }

  private fun widgetDateKey(calendar: Calendar): String = String.format(
    Locale.US,
    "%04d-%02d-%02d",
    calendar.get(Calendar.YEAR),
    calendar.get(Calendar.MONTH) + 1,
    calendar.get(Calendar.DAY_OF_MONTH),
  )

  private fun loadScheduleJsonObjects(context: Context): List<JSONObject> =
    listOfNotNull(
      loadScheduleJsonObject(context),
      loadPrevWeekScheduleJsonObject(context),
      loadNextWeekScheduleJsonObject(context),
    )

  private fun loadNextWeekScheduleJsonObject(context: Context): JSONObject? {
    return loadOffsetWeekScheduleJsonObject(context, offsetWeeks = 1)
  }

  private fun loadPrevWeekScheduleJsonObject(context: Context): JSONObject? {
    return loadOffsetWeekScheduleJsonObject(context, offsetWeeks = -1)
  }

  private fun loadOffsetWeekScheduleJsonObject(context: Context, offsetWeeks: Int): JSONObject? {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val userId = prefs.getString("${FLUTTER_PREFIX}account", null)?.takeIf { it.isNotBlank() } ?: return null
    val baseTerm =
      prefs.getString("$KEY_WIDGET_TERM_PREFIX$userId", null)?.takeIf { it.isNotBlank() }
        ?: prefs.getString("$KEY_LAST_TERM_PREFIX$userId", null)?.takeIf { it.isNotBlank() }
        ?: return null
    val baseWeekStr =
      prefs.getString("$KEY_WIDGET_WEEK_PREFIX$userId", null)?.takeIf { it.isNotBlank() }
        ?: prefs.getString("$KEY_LAST_WEEK_PREFIX$userId", null)?.takeIf { it.isNotBlank() }
        ?: return null
    val baseWeek = baseWeekStr.toIntOrNull() ?: return null

    val targetWeek = (baseWeek + offsetWeeks).toString()
    val scheduleKey = "${FLUTTER_PREFIX}schedule_${userId}_${baseTerm}_$targetWeek"
    val jsonStr = prefs.getString(scheduleKey, null) ?: return null
    return try {
      JSONObject(jsonStr)
    } catch (_: Exception) {
      null
    }
  }

  fun loadCoursesByWeekdayFromSchedule(context: Context, data: JSONObject, weekDay: String): List<CourseItem> {
    return loadCoursesFromEvents(context, data.optJSONArray("eventList"), weekDay)
  }

  private fun loadCoursesFromEvents(
    context: Context,
    events: JSONArray?,
    weekDay: String? = null,
  ): List<CourseItem> {
    if (events == null) return emptyList()
    val courseColorMap = loadCourseColorIndexMap(context)
    val sessionClockMap = loadSessionClockMap(context)
    val result = ArrayList<CourseItem>(events.length())

    for (i in 0 until events.length()) {
      val e = events.optJSONObject(i) ?: continue
      val eWeekDay = e.optString("weekDay", "")
      if (weekDay != null && eWeekDay != weekDay) continue

      val rawName = e.optString("eventName", "")
      val courseKey = buildCourseColorKey(rawName)
      val name = rawName.ifBlank { "课程" }
      val location = e.optString("address", "").trim()
      val (campus, classroom) = splitCampusAndClassroom(location)
      val teacher = e.optString("memberName", "").ifBlank { " " }

      val start = e.optInt("sessionStart", -1)
      val last = e.optInt("sessionLast", -1)
      val periods =
        if (start > 0 && last > 0) {
          val end = start + last - 1
          "第$start-${end}节"
        } else {
          val arr = e.optJSONArray("sessionList")
          if (arr != null && arr.length() > 0) {
            "第${joinIntArray(arr)}节"
          } else {
            ""
          }
        }
      val sortOrder =
        when {
          start > 0 -> start
          else -> minSessionStart(e.optJSONArray("sessionList")) ?: Int.MAX_VALUE
        }

      val eventId = e.optString("eventID", "").ifBlank { null }
      val colorIndex = resolveColorIndex(
        (e.opt("colorIndex") as? Number)?.toInt(),
        courseColorMap[courseKey],
        courseKey,
      )
      val clockRange = formatSessionClockRange(sessionNumbersOfEvent(e), sessionClockMap)
      result.add(
        CourseItem(
          eventId = eventId,
          courseKey = courseKey,
          name = name,
          campus = campus,
          classroom = classroom,
          teacher = teacher,
          periods = periods,
          colorIndex = colorIndex,
          sortOrder = sortOrder,
          startTime = clockRange?.first.orEmpty(),
          endTime = clockRange?.second.orEmpty(),
          startMinuteOfDay = courseStartMinute(sessionNumbersOfEvent(e), sessionClockMap),
        ),
      )
    }

    result.sortWith(compareBy<CourseItem> { it.sortOrder }.thenBy { it.periods })
    return result
  }

  fun loadTodayCourses(context: Context): List<CourseItem> {
    return loadCoursesByDayOffset(context, 0)
  }

  fun loadNextCourse(context: Context): CourseItem? {
    return selectNextCourse(loadTodayCourses(context))
  }

  fun loadTodayCourseStateText(context: Context): String {
    return loadEmptyStateText(context, 0)
  }

  internal fun selectNextCourse(courses: List<CourseItem>): CourseItem? {
    return courses.firstOrNull { it.kind == "exam" && it.startAtMillis != null &&
      it.startAtMillis <= WidgetRenderSnapshot.nowMillis() &&
      (it.endAtMillis ?: 0L) > WidgetRenderSnapshot.nowMillis() }
      ?: courses.minWithOrNull(compareBy<CourseItem> { it.startMinuteOfDay ?: Int.MAX_VALUE }
        .thenBy { it.sortOrder }.thenBy { it.periods })
  }

  private data class TodayInfo(
    val weekDay: String,
    val dateText: String,
    val weekText: String,
  )

  private fun loadTodayWeekDayAndDate(context: Context): TodayInfo? {
    val targetDate = widgetCalendar()
    val data = loadScheduleJsonObjectForDate(context, targetDate) ?: return null
    return loadTodayWeekDayAndDateFromSchedule(data, targetDate)
  }

  private fun loadTodayWeekDayAndDateFromSchedule(
    data: JSONObject,
    targetDate: Calendar,
  ): TodayInfo? {
    val weekDayList = data.optJSONArray("weekDayList") ?: return null
    for (i in 0 until weekDayList.length()) {
      val d = weekDayList.optJSONObject(i) ?: continue
      val weekDay = d.optString("weekDay", "")
      val weekDate = d.optString("weekDate", "")
      if (weekDate.isNotBlank() && isSameAsDate(weekDate, targetDate)) {
        return todayInfoFromScheduleDay(weekDay, weekDate)
      }
    }
    // A weekday without a date cannot prove that this cached week covers the
    // target. The caller will use a clock-derived Beijing date as a safe header.
    return null
  }

  private fun todayInfoFromScheduleDay(
    weekDay: String,
    weekDate: String,
  ): TodayInfo? {
    val computedWeekDay = mondayBasedWeekdayFromWeekDateText(weekDate)
    val normalizedWeekDay = computedWeekDay?.toString() ?: weekDay
    if (normalizedWeekDay.isBlank() && weekDate.isBlank()) return null
    val weekText =
      normalizedWeekDay
        .toIntOrNull()
        ?.let { "周${toChineseWeekday(it)}" }
        .orEmpty()
    return TodayInfo(
      weekDay = normalizedWeekDay,
      dateText = weekDate,
      weekText = weekText,
    )
  }

  fun loadScheduleJsonObject(context: Context): JSONObject? {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val userId = prefs.getString("${FLUTTER_PREFIX}account", null)?.takeIf { it.isNotBlank() } ?: return null

    val term =
      prefs.getString("$KEY_WIDGET_TERM_PREFIX$userId", null)?.takeIf { it.isNotBlank() }
        ?: prefs.getString("$KEY_LAST_TERM_PREFIX$userId", null)?.takeIf { it.isNotBlank() }
        ?: return null
    val week =
      prefs.getString("$KEY_WIDGET_WEEK_PREFIX$userId", null)?.takeIf { it.isNotBlank() }
        ?: prefs.getString("$KEY_LAST_WEEK_PREFIX$userId", null)?.takeIf { it.isNotBlank() }
        ?: return null

    val scheduleKey = "${FLUTTER_PREFIX}schedule_${userId}_${term}_$week"
    val jsonStr = prefs.getString(scheduleKey, null) ?: return null

    return try {
      JSONObject(jsonStr)
    } catch (_: Exception) {
      null
    }
  }

  fun loadDisplayedScheduleFingerprint(context: Context): String {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val account = prefs.getString("${FLUTTER_PREFIX}account", null)?.trim().orEmpty()
    val term =
      prefs.getString("$KEY_WIDGET_TERM_PREFIX$account", null)?.trim().orEmpty()
        .ifBlank { prefs.getString("$KEY_LAST_TERM_PREFIX$account", null)?.trim().orEmpty() }
    val week =
      prefs.getString("$KEY_WIDGET_WEEK_PREFIX$account", null)?.trim().orEmpty()
        .ifBlank { prefs.getString("$KEY_LAST_WEEK_PREFIX$account", null)?.trim().orEmpty() }
    val scheduleJson =
      if (account.isNotBlank() && term.isNotBlank() && week.isNotBlank()) {
        prefs.getString("${FLUTTER_PREFIX}schedule_${account}_${term}_$week", null)
      } else {
        null
      }
    val snapshot = WidgetRenderSnapshot.current.get()
    val examJson = if (snapshot == null) {
      loadExamCache(prefs, account)
    } else {
      loadExams(context)
      snapshot.examCacheRaw
    }
    return sha256Hex(displayedScheduleFingerprint(account, term, week, scheduleJson) + "\u0000" + examJson.orEmpty())
  }

  internal fun displayedScheduleFingerprint(
    account: String,
    term: String,
    week: String,
    scheduleJson: String?,
  ): String {
    return sha256Hex("$account\u0000$term\u0000$week\u0000${scheduleJson.orEmpty()}")
  }

  private fun sha256Hex(value: String): String =
    MessageDigest
      .getInstance("SHA-256")
      .digest(value.toByteArray())
      .joinToString("") { "%02x".format(it) }

  private fun isSameAsDate(weekDateText: String, targetDate: Calendar): Boolean {
    val parsed = extractScheduleDate(weekDateText) ?: return false
    return isSameAsDate(parsed, targetDate)
  }

  private fun isSameAsDate(
    parsed: ParsedScheduleDate,
    targetDate: Calendar,
  ): Boolean {
    if (parsed.year != null && parsed.year != targetDate.get(Calendar.YEAR)) return false
    return parsed.month == targetDate.get(Calendar.MONTH) + 1 &&
      parsed.day == targetDate.get(Calendar.DAY_OF_MONTH)
  }

  private fun isSameCalendarDate(first: Calendar, second: Calendar): Boolean {
    return first.get(Calendar.YEAR) == second.get(Calendar.YEAR) &&
      first.get(Calendar.DAY_OF_YEAR) == second.get(Calendar.DAY_OF_YEAR)
  }

  private fun mondayBasedWeekdayFromWeekDateText(weekDateText: String): Int? {
    val parsed = extractScheduleDate(weekDateText) ?: return null
    val calNow = widgetCalendar()
    val nowYear = calNow.get(Calendar.YEAR)
    val nowMonth = calNow.get(Calendar.MONTH) + 1
    val nowDay = calNow.get(Calendar.DAY_OF_MONTH)

    val base = widgetCalendar().apply {
      set(Calendar.YEAR, parsed.year ?: nowYear)
      set(Calendar.MONTH, parsed.month - 1)
      set(Calendar.DAY_OF_MONTH, parsed.day)
      set(Calendar.HOUR_OF_DAY, 0)
      set(Calendar.MINUTE, 0)
      set(Calendar.SECOND, 0)
      set(Calendar.MILLISECOND, 0)
    }

    val nowDate = widgetCalendar().apply {
      set(Calendar.YEAR, nowYear)
      set(Calendar.MONTH, nowMonth - 1)
      set(Calendar.DAY_OF_MONTH, nowDay)
      set(Calendar.HOUR_OF_DAY, 0)
      set(Calendar.MINUTE, 0)
      set(Calendar.SECOND, 0)
      set(Calendar.MILLISECOND, 0)
    }

    val diffDays = ((base.timeInMillis - nowDate.timeInMillis) / MILLIS_PER_DAY).toInt()
    if (parsed.year == null && kotlin.math.abs(diffDays) > 183) {
      val adjustedYear = if (diffDays > 0) nowYear - 1 else nowYear + 1
      base.set(Calendar.YEAR, adjustedYear)
    }

    return toMondayBasedWeekday(base)
  }

  private fun extractScheduleDate(raw: String): ParsedScheduleDate? {
    val s = raw.trim()
    if (s.isEmpty()) return null

    val normalized = s.replace('/', '-').replace('.', '-')
    val fullDate = Regex("""^(\d{4})-(\d{1,2})-(\d{1,2})$""").matchEntire(normalized)
    val monthDay = Regex("""^(\d{1,2})-(\d{1,2})$""").matchEntire(normalized)
    val year = fullDate?.groupValues?.get(1)?.toIntOrNull()
    val month =
      (fullDate?.groupValues?.get(2) ?: monthDay?.groupValues?.get(1))
        ?.toIntOrNull() ?: return null
    val day =
      (fullDate?.groupValues?.get(3) ?: monthDay?.groupValues?.get(2))
        ?.toIntOrNull() ?: return null

    val parsed = ParsedScheduleDate(year = year, month = month, day = day)
    val validationYear = year ?: 2000
    if (validationYear !in 1..9999) return null
    if (createScheduleCalendar(validationYear, month, day) == null) return null
    return parsed
  }

  private fun resolveScheduleDate(
    parsed: ParsedScheduleDate,
    reference: Calendar,
  ): Calendar? {
    parsed.year?.let { return createScheduleCalendar(it, parsed.month, parsed.day) }

    val referenceYear = reference.get(Calendar.YEAR)
    var candidate = createScheduleCalendar(referenceYear, parsed.month, parsed.day) ?: return null
    val referenceDay =
      createScheduleCalendar(
        referenceYear,
        reference.get(Calendar.MONTH) + 1,
        reference.get(Calendar.DAY_OF_MONTH),
      ) ?: return null
    val diffDays = (candidate.timeInMillis - referenceDay.timeInMillis) / MILLIS_PER_DAY
    if (kotlin.math.abs(diffDays) > 183L) {
      val adjustedYear = if (diffDays > 0L) referenceYear - 1 else referenceYear + 1
      candidate = createScheduleCalendar(adjustedYear, parsed.month, parsed.day) ?: return null
    }
    return candidate
  }

  private fun createScheduleCalendar(
    year: Int,
    month: Int,
    day: Int,
  ): Calendar? {
    if (year !in 1..9999 || month !in 1..12 || day !in 1..31) return null
    val calendar =
      Calendar.getInstance(WIDGET_TIME_ZONE).apply {
        isLenient = false
        clear()
        set(year, month - 1, day, 0, 0, 0)
        set(Calendar.MILLISECOND, 0)
      }
    return try {
      calendar.timeInMillis
      calendar
    } catch (_: IllegalArgumentException) {
      null
    }
  }

  private fun toMondayBasedWeekday(calendar: Calendar): Int {
    val dayOfWeek = calendar.get(Calendar.DAY_OF_WEEK)
    return (dayOfWeek + 5) % 7 + 1
  }

  private fun toChineseWeekday(mondayBased: Int): String {
    return when (mondayBased) {
      1 -> "一"
      2 -> "二"
      3 -> "三"
      4 -> "四"
      5 -> "五"
      6 -> "六"
      7 -> "日"
      else -> "一"
    }
  }

  private fun joinIntArray(arr: JSONArray): String {
    val sb = StringBuilder()
    for (i in 0 until arr.length()) {
      val v = arr.optInt(i, -1)
      if (v <= 0) continue
      if (sb.isNotEmpty()) sb.append(",")
      sb.append(v)
    }
    return sb.toString()
  }

  private fun minSessionStart(arr: JSONArray?): Int? {
    if (arr == null || arr.length() == 0) return null
    var min: Int? = null
    for (i in 0 until arr.length()) {
      val v = arr.optInt(i, -1)
      if (v <= 0) continue
      if (min == null || v < min) min = v
    }
    return min
  }

  private fun splitCampusAndClassroom(raw: String): Pair<String, String> {
    val s = raw.trim()
    if (s.isBlank()) return " " to " "

    val lines = s.split("\n").map { it.trim() }.filter { it.isNotBlank() }
    if (lines.size >= 2) {
      return lines[0] to lines[1]
    }

    val campusIdx = s.indexOf("校区")
    if (campusIdx >= 0) {
      val campus = s.substring(0, campusIdx + 2).trim().ifBlank { " " }
      val classroom =
        s.substring(campusIdx + 2)
          .trim()
          .trimStart(' ', '-', '—', '－', '·', '•', '：', ':')
          .ifBlank { " " }
      return campus to classroom
    }

    val wsParts = s.split(Regex("\\s+"), limit = 2)
    if (wsParts.size == 2) {
      val campus = wsParts[0].trim().ifBlank { " " }
      val classroom = wsParts[1].trim().ifBlank { " " }
      return campus to classroom
    }

    val splitChars = charArrayOf('-', '—', '－', '·', '•', '|', '/', '\\')
    for (i in 1 until s.length - 1) {
      if (splitChars.contains(s[i])) {
        val campus = s.substring(0, i).trim().ifBlank { " " }
        val classroom = s.substring(i + 1).trim().ifBlank { " " }
        return campus to classroom
      }
    }

    return " " to s.ifBlank { " " }
  }

  private fun loadCourseColorIndexMap(context: Context): Map<String, Int> {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val account = prefs.getString("${FLUTTER_PREFIX}account", null)?.trim().orEmpty().ifEmpty { ANONYMOUS_SCOPE }
    val term =
      prefs.getString("$KEY_WIDGET_TERM_PREFIX$account", null)?.takeIf { it.isNotBlank() }
        ?: prefs.getString("$KEY_LAST_TERM_PREFIX$account", null)?.takeIf { it.isNotBlank() }
        ?: return emptyMap()
    val raw = prefs.getString("$KEY_COURSE_COLOR_MAP_PREFIX$account|${term.trim()}", null)
      ?: return emptyMap()
    return try {
      val obj = JSONObject(raw)
      val result = HashMap<String, Int>(obj.length())
      val keys = obj.keys()
      while (keys.hasNext()) {
        val key = keys.next()
        val index = obj.opt(key) as? Number ?: continue
        result[key] = index.toInt()
      }
      result
    } catch (_: Exception) {
      emptyMap()
    }
  }

  private fun buildCourseColorKey(eventName: String): String {
    val normalized = eventName.trim()
    return if (normalized.isEmpty()) "未命名课程" else normalized
  }

  internal fun resolveColorIndex(
    eventColorIndex: Int?,
    assignedColorIndex: Int?,
    courseKey: String,
  ): Int = eventColorIndex ?: assignedColorIndex ?: fallbackColorIndex(courseKey)

  private fun fallbackColorIndex(courseKey: String): Int =
    (buildCourseColorKey(courseKey).hashCode() and Int.MAX_VALUE) % WidgetCoursePalette.size

  internal fun filterStartedCourses(
    courses: List<CourseItem>,
    nowMinutes: Int,
    dayOffset: Int = 0,
  ): List<CourseItem> {
    if (dayOffset != 0 || nowMinutes < 0) return courses
    return courses.filter { course ->
      val start = course.startMinuteOfDay
      start == null || start !in 0 until 24 * 60 || nowMinutes < start
    }
  }

  private fun nextCourseBoundaryAtMillisToday(
    context: Context,
    nowMillis: Long,
  ): Long? {
    val nowCalendar = widgetCalendar(nowMillis)
    val projectedDay = loadProjectedDay(context, nowCalendar)
    if (projectedDay?.optString("kind", "") == "holiday") return null
    val sessionClockMap = loadSessionClockMap(context)
    if (sessionClockMap.isEmpty()) return null

    val events = projectedDay?.optJSONArray("events")
      ?: loadScheduleJsonObjectForDate(context, nowCalendar)
        ?.optJSONArray("eventList")
      ?: return null
    val fallbackWeekday = toMondayBasedWeekday(nowCalendar).toString()
    val sessionGroups = ArrayList<List<Int>>()

    for (i in 0 until events.length()) {
      val event = events.optJSONObject(i) ?: continue
      if (projectedDay == null && event.optString("weekDay", "") != fallbackWeekday) {
        continue
      }
      val sessionNums = sessionNumbersOfEvent(event)
      if (sessionNums.isNotEmpty()) sessionGroups.add(sessionNums)
    }
    val nextBoundaryMinute =
      nextCourseBoundaryMinuteOfDay(
        sessionGroups,
        sessionClockMap,
        currentMinuteOfDay(nowCalendar),
      ) ?: return null
    return minuteOfDayToMillis(nextBoundaryMinute, nowCalendar)
  }

  internal fun nextCourseBoundaryMinuteOfDay(
    sessionGroups: List<List<Int>>,
    sessionClockMap: Map<Int, Pair<Int, Int>>,
    nowMinutes: Int,
  ): Int? {
    if (sessionGroups.isEmpty() || sessionClockMap.isEmpty() || nowMinutes < 0) return null
    var best: Int? = null
    for (sessionNums in sessionGroups) {
      val start = courseStartMinute(sessionNums, sessionClockMap) ?: continue
      if (start > nowMinutes && (best == null || start < best!!)) {
        best = start
      }
    }
    return best
  }

  internal fun courseStartMinute(
    sessionNums: List<Int>,
    sessionClockMap: Map<Int, Pair<Int, Int>>,
  ): Int? {
    // A later session cannot stand in for the missing first session of a block.
    val firstSession = sessionNums.filter { it > 0 }.minOrNull() ?: return null
    return sessionClockMap[firstSession]?.first?.takeIf { it in 0 until 24 * 60 }
  }

  internal fun sessionClockRange(
    sessionNums: List<Int>,
    sessionClockMap: Map<Int, Pair<Int, Int>>,
  ): Pair<Int, Int>? {
    val normalized = sessionNums.filter { it > 0 }.distinct()
    if (normalized.isEmpty() || sessionClockMap.isEmpty()) return null
    var minStart: Int? = null
    var maxEnd: Int? = null
    for (sessionNum in normalized) {
      val clock = sessionClockMap[sessionNum] ?: return null
      if (clock.first !in 0 until 24 * 60 || clock.second < clock.first) return null
      if (minStart == null || clock.first < minStart!!) minStart = clock.first
      if (maxEnd == null || clock.second > maxEnd!!) maxEnd = clock.second
    }
    return minStart?.let { start -> maxEnd?.let { end -> start to end } }
  }

  internal fun formatSessionClockRange(
    sessionNums: List<Int>,
    sessionClockMap: Map<Int, Pair<Int, Int>>,
  ): Pair<String, String>? {
    val range = sessionClockRange(sessionNums, sessionClockMap) ?: return null
    return formatMinuteOfDay(range.first) to formatMinuteOfDay(range.second)
  }

  private fun formatMinuteOfDay(minuteOfDay: Int): String {
    if (minuteOfDay < 0) return ""
    val normalized = minuteOfDay % (24 * 60)
    val hour = normalized / 60
    val minute = normalized % 60
    return "${hour.toString().padStart(2, '0')}:${minute.toString().padStart(2, '0')}"
  }

  private fun loadSessionClockMap(context: Context): Map<Int, Pair<Int, Int>> {
    val snapshot = WidgetRenderSnapshot.current.get()
    snapshot?.sessionClocks?.let { return it }
    val clocks = readSessionClockMap(context)
    snapshot?.sessionClocks = clocks
    return clocks
  }

  private fun readSessionClockMap(context: Context): Map<Int, Pair<Int, Int>> {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val raw = prefs.getString(KEY_TIME_INFO_CACHE, null)
    if (raw.isNullOrBlank()) return emptyMap()
    return try {
      val decoded = JSONObject(raw)
      val items = decoded.optJSONArray("items") ?: return emptyMap()
      val result = HashMap<Int, Pair<Int, Int>>(items.length())
      for (i in 0 until items.length()) {
        val item = items.optJSONObject(i) ?: continue
        val sessionNum = item.optInt("sessionNum", -1)
        if (sessionNum <= 0) continue
        val start = parseTimeToMinute(item.optString("startTime", "")) ?: continue
        val endRaw = parseTimeToMinute(item.optString("endTime", "")) ?: continue
        val end = if (endRaw < start) endRaw + 24 * 60 else endRaw
        result[sessionNum] = start to end
      }
      result
    } catch (_: Exception) {
      emptyMap()
    }
  }

  private fun parseTimeToMinute(raw: String): Int? {
    val m = Regex("""(\d{1,2})\s*[:：]\s*(\d{1,2})""").find(raw.trim()) ?: return null
    val hour = m.groupValues[1].toIntOrNull() ?: return null
    val minute = m.groupValues[2].toIntOrNull() ?: return null
    if (hour !in 0..23 || minute !in 0..59) return null
    return hour * 60 + minute
  }

  private fun sessionNumbersOfEvent(event: JSONObject): List<Int> {
    val start = event.optInt("sessionStart", -1)
    val last = event.optInt("sessionLast", -1)
    if (start > 0 && last > 0) {
      val end = start + last - 1
      return (start..end).toList()
    }
    val arr = event.optJSONArray("sessionList") ?: return emptyList()
    val result = ArrayList<Int>(arr.length())
    for (i in 0 until arr.length()) {
      val n = arr.optInt(i, -1)
      if (n > 0) result.add(n)
    }
    return result
  }

  private fun currentMinuteOfDay(calendar: Calendar = widgetCalendar()): Int {
    return calendar.get(Calendar.HOUR_OF_DAY) * 60 + calendar.get(Calendar.MINUTE)
  }

  private fun minuteOfDayToMillis(
    minuteOfDay: Int,
    baseDate: Calendar,
  ): Long {
    val cal = (baseDate.clone() as Calendar).apply {
      set(Calendar.HOUR_OF_DAY, 0)
      set(Calendar.MINUTE, 0)
      set(Calendar.SECOND, 0)
      set(Calendar.MILLISECOND, 0)
      add(Calendar.MINUTE, minuteOfDay)
    }
    return cal.timeInMillis
  }

  internal fun nextDayRefreshAtMillis(nowMillis: Long): Long {
    val cal = widgetCalendar(nowMillis).apply {
      add(Calendar.DAY_OF_YEAR, 1)
      set(Calendar.HOUR_OF_DAY, 0)
      set(Calendar.MINUTE, 0)
      set(Calendar.SECOND, 0)
      set(Calendar.MILLISECOND, 0)
    }
    return cal.timeInMillis
  }
}
