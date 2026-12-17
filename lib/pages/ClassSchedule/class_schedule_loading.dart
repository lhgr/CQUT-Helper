part of 'ClassSchedule.dart';

extension _ClassScheduleLoading on _ClassscheduleViewState {
  Future<void> _loadInitialData() async {
    final generation = _viewGeneration;
    final elapsed = Stopwatch()..start();
    await _settingsManager.load();
    if (!mounted || generation != _viewGeneration) return;
    _setState(() {});

    unawaited(
      _controller.loadTimeInfoFromCacheIfAny().then((loaded) {
        if (loaded) _setState(() {});
      }),
    );
    unawaited(
      _controller.refreshTimeInfoIfEnabled().then((changed) {
        if (changed) _setState(() {});
      }),
    );

    final cachedData = await _controller.loadFromCache();
    if (!mounted || generation != _viewGeneration) return;
    var shouldRefreshCurrentWeek = true;
    var currentWeekScheduledPrefetch = false;
    if (cachedData != null) {
      _processLoadedData(cachedData, isInitial: true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        AppLogger.I.info(
          'ClassSchedule',
          'initial cached schedule displayed',
          fields: {
            'stage': 'initial_cached_schedule',
            'duration_ms': elapsed.elapsedMilliseconds,
          },
        );
      });
      await _syncToDeviceDate();
      if (!mounted || generation != _viewGeneration) return;
      await _loadRefreshSnapshot();
      if (!mounted || generation != _viewGeneration) return;
      final visibleData = _currentScheduleData ?? cachedData;
      final coversToday = ScheduleDate.dataCoversDate(
        visibleData,
        DateTime.now(),
      );
      final fresh = coversToday && await _controller.isFresh(visibleData);
      if (!mounted || generation != _viewGeneration) return;
      if (fresh) {
        _controller.hydrateCurrentStatusFromCache(visibleData);
        shouldRefreshCurrentWeek = false;
        _setState(() {
          _loading = false;
        });
      }
    }

    if (shouldRefreshCurrentWeek) {
      final refreshed = await _loadFromNetwork(fromInitialBoot: true);
      currentWeekScheduledPrefetch = refreshed != null;
      if (refreshed == null &&
          (_error == null || _currentScheduleData == null)) {
        _initialBootRequestPending = false;
        return;
      }
    }
    _initialBootRequestPending = false;

    final afterLoadGeneration = _viewGeneration;
    await _consumePendingChangesIfAny();
    if (!mounted || afterLoadGeneration != _viewGeneration) return;

    if (_currentScheduleData != null) {
      final currentData = _currentScheduleData!;
      unawaited(
        _loadAcademicCalendar(
          (currentData.yearTerm ?? '').trim(),
          checkDue: true,
        ),
      );
      if (!currentWeekScheduledPrefetch) {
        _schedulePrefetch(currentData);
      }
      _scheduleDeferredInitialWork(currentData);
    }
  }

  void _scheduleDeviceDateCheck() {
    _deviceDateTimer?.cancel();
    final now = DateTime.now();
    final nextDay = DateTime(now.year, now.month, now.day + 1);
    _deviceDateTimer = Timer(nextDay.difference(now), () {
      unawaited(_syncToDeviceDate());
      _scheduleDeviceDateCheck();
    });
  }

  Future<void> _syncToDeviceDate() async {
    final generation = _viewGeneration;
    final anchor = _currentScheduleData;
    final weeks = _weekList;
    if (!mounted || anchor == null || weeks == null) return;
    final now = DateTime.now();
    final targetWeek = ScheduleDate.weekNumberForDate(anchor, now);
    final term = anchor.yearTerm;
    if (targetWeek == null || term == null) {
      _setState(() {});
      return;
    }
    final today = DateTime(now.year, now.month, now.day);
    final targetIndex = weeks.indexOf(targetWeek.toString());
    if (targetIndex < 0) {
      _setState(() {});
      return;
    }
    var target = _weekCache[targetWeek];
    target ??= await _controller.loadFromCache(
      weekNum: targetWeek.toString(),
      yearTerm: term,
    );
    if (!mounted || generation != _viewGeneration || _currentTerm != term) {
      return;
    }
    if (target == null || !ScheduleDate.dataCoversDate(target, today)) {
      _setState(() {});
      return;
    }
    _weekCache[targetWeek] = target;
    _controller.hydrateCurrentStatusFromCache(target);
    if (_followDeviceWeek) {
      _setState(() {
        _currentScheduleData = target;
        _currentWeekIndex = targetIndex;
        final controller = _pageController;
        if (controller == null || !controller.hasClients) {
          controller?.dispose();
          _pageController = PageController(initialPage: targetIndex);
        }
      });
      final controller = _pageController;
      if (controller != null && controller.hasClients) {
        controller.jumpToPage(targetIndex);
      }
    } else {
      _setState(() {});
    }
  }

  void _scheduleDeferredInitialWork(
    ScheduleData currentData, {
    Duration delay = const Duration(milliseconds: 1200),
  }) {
    _deferredBackgroundData = currentData;
    if (_initialBackgroundSyncStarted) {
      _scheduleAllWeeksPrefetch(currentData);
      return;
    }
    _initialBackgroundSyncTimer?.cancel();
    if (_weekPageScrolling) return;
    _initialBackgroundSyncTimer = Timer(delay, () {
      if (!mounted || _weekPageScrolling || _initialBackgroundSyncStarted) {
        return;
      }
      _initialBackgroundSyncStarted = true;
      unawaited(_runDeferredInitialSync(currentData));
    });
  }

  Future<void> _runDeferredInitialSync(ScheduleData currentData) async {
    final generation = _viewGeneration;
    final selection = _controller.selectionVersion;
    bool current() =>
        mounted &&
        generation == _viewGeneration &&
        selection == _controller.selectionVersion;
    try {
      final changes = _settingsManager.backgroundPollingEnabled
          ? await _updateManager.checkForUpdates(
              currentData,
              trigger: 'foreground_initial_sync',
            )
          : const <ScheduleWeekChange>[];
      if (!current()) return;
      if (changes.isNotEmpty) {
        _showUpdateNotification(changes);
      } else {
        await _runSilentFallbackSync(currentData);
      }
    } finally {
      if (current()) {
        _scheduleAllWeeksPrefetch(_currentScheduleData ?? currentData);
      }
    }
  }

  void _resetDeferredWork() {
    _controller.cancelPrefetch();
    _initialBackgroundSyncTimer?.cancel();
    _allWeeksPrefetchTimer?.cancel();
    _prefetchScope = null;
    _prefetchWeekList = null;
    _initialBackgroundSyncStarted = false;
    _allWeeksPrefetchInFlight = false;
    _allWeeksPrefetchComplete = false;
    _allWeeksPrefetchAttempted = false;
    _deferredBackgroundData = null;
  }

  void _scheduleAllWeeksPrefetch(
    ScheduleData currentData, {
    Duration delay = const Duration(milliseconds: 500),
  }) {
    final scope = '${_controller.userId}|${currentData.yearTerm}';
    if (_prefetchScope != scope) {
      if (_prefetchScope != null) _resetDeferredWork();
      _prefetchScope = scope;
    }
    final weekList = currentData.weekList?.join('|');
    if (_prefetchWeekList != weekList) {
      _prefetchWeekList = weekList;
      _allWeeksPrefetchComplete = false;
    }
    _deferredBackgroundData = currentData;
    if (_allWeeksPrefetchAttempted ||
        _weekPageScrolling ||
        _allWeeksPrefetchInFlight ||
        _allWeeksPrefetchComplete) {
      return;
    }
    _allWeeksPrefetchTimer?.cancel();
    _allWeeksPrefetchTimer = Timer(delay, () {
      if (!mounted ||
          _weekPageScrolling ||
          _allWeeksPrefetchInFlight ||
          _allWeeksPrefetchComplete) {
        return;
      }
      unawaited(_runAllWeeksPrefetch(currentData));
    });
  }

  Future<void> _runAllWeeksPrefetch(ScheduleData currentData) async {
    final scope = _prefetchScope;
    _allWeeksPrefetchInFlight = true;
    var resumeCancelled = false;
    try {
      final result = await _controller.prefetchAllWeeksInBackground(
        currentData,
        null,
      );
      if (!mounted || scope != _prefetchScope) return;
      resumeCancelled = !result.completed && result.failedWeeks.isEmpty;
      _allWeeksPrefetchAttempted = result.failedWeeks.isNotEmpty;
      _allWeeksPrefetchComplete =
          result.completed && result.failedWeeks.isEmpty;
    } catch (error, stackTrace) {
      if (!mounted || scope != _prefetchScope) return;
      _allWeeksPrefetchAttempted = true;
      AppLogger.I.error(
        'ClassSchedule',
        'background prefetch failed',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      if (scope == _prefetchScope) {
        _allWeeksPrefetchInFlight = false;
        if (resumeCancelled && mounted && !_weekPageScrolling) {
          _scheduleAllWeeksPrefetch(_currentScheduleData ?? currentData);
        }
      }
    }
  }

  void _onWeekPageScrollActivityChanged(bool scrolling) {
    if (_weekPageScrolling == scrolling) return;
    _weekPageScrolling = scrolling;
    if (scrolling) {
      _initialBackgroundSyncTimer?.cancel();
      _allWeeksPrefetchTimer?.cancel();
      _controller.cancelPrefetch();
      return;
    }

    final currentData = _currentScheduleData ?? _deferredBackgroundData;
    if (currentData == null) return;
    _schedulePrefetch(currentData);
    if (!_initialBackgroundSyncStarted) {
      _scheduleDeferredInitialWork(currentData);
    } else if (!_allWeeksPrefetchComplete) {
      _scheduleAllWeeksPrefetch(currentData);
    }
  }

  Future<void> _runSilentFallbackSync(ScheduleData currentData) async {
    final generation = _viewGeneration;
    final silentChanges = await _controller
        .silentCheckRecentWeeksForChangesDetailed(currentData);
    if (!mounted || generation != _viewGeneration || silentChanges.isEmpty) {
      return;
    }
    _syncCurrentWeekFromCache();
  }

  void _syncCurrentWeekFromCache() {
    if (!mounted || _weekList == null) return;
    if (_currentWeekIndex < 0 || _currentWeekIndex >= _weekList!.length) return;
    final week = _weekList![_currentWeekIndex];
    final wInt = int.tryParse(week) ?? 0;
    final refreshed = _weekCache[wInt];
    if (refreshed == null) return;
    _setState(() {
      _currentScheduleData = refreshed;
    });
  }

  void _processLoadedData(
    ScheduleData data, {
    bool isInitial = false,
    bool keepCurrentSelection = false,
  }) {
    if (data.weekNum == null ||
        data.weekList == null ||
        data.weekList!.isEmpty) {
      return;
    }

    _controller.processLoadedData(data);
    unawaited(OnboardingManager.instance.markScheduleReady());
    final calendarTerm = (data.yearTerm ?? '').trim();
    if (calendarTerm.isNotEmpty) {
      unawaited(_loadAcademicCalendar(calendarTerm));
    }

    _setState(() {
      final newIndex = _controller.weekList!.indexOf(data.weekNum!);
      final hasValidCurrentIndex =
          _weekList != null &&
          _currentWeekIndex >= 0 &&
          _currentWeekIndex < _weekList!.length;

      if (keepCurrentSelection && hasValidCurrentIndex) {
        final selectedWeek = _weekList![_currentWeekIndex];
        final selectedWeekInt = int.tryParse(selectedWeek) ?? -1;
        _currentScheduleData = _weekCache[selectedWeekInt] ?? data;
      } else {
        _currentScheduleData = data;
      }

      if (newIndex != -1) {
        final targetIndex = keepCurrentSelection && hasValidCurrentIndex
            ? _currentWeekIndex
            : newIndex;
        if (_pageController == null) {
          _currentWeekIndex = targetIndex;
          _pageController = PageController(initialPage: targetIndex);
        } else if (_currentWeekIndex != newIndex &&
            !isInitial &&
            !keepCurrentSelection) {
          _currentWeekIndex = newIndex;
          _pageController!.jumpToPage(newIndex);
        }
      }
    });
  }

  Future<ScheduleData?> _loadFromNetwork({
    String? weekNum,
    String? yearTerm,
    bool updateWidgetPins = false,
    bool fromInitialBoot = false,
  }) => AppLogger.I.runWithTraceIdAsync(
    AppLogger.I.currentTraceId ?? AppLogger.I.newTraceId(),
    () => _loadFromNetworkInOperation(
      weekNum: weekNum,
      yearTerm: yearTerm,
      updateWidgetPins: updateWidgetPins,
      fromInitialBoot: fromInitialBoot,
    ),
  );

  Future<ScheduleData?> _loadFromNetworkInOperation({
    String? weekNum,
    String? yearTerm,
    required bool updateWidgetPins,
    required bool fromInitialBoot,
  }) async {
    final generation = ++_viewGeneration;
    _cancelLocation();
    _failedWeeks.clear();
    if (yearTerm != null && yearTerm != _currentTerm) _resetDeferredWork();
    _allWeeksPrefetchAttempted = false;

    _setState(() {
      _loading = true;
      _error = null;
    });

    int? selection;
    var cancelled = false;
    try {
      await _controller.loadCredentials();
      if (!mounted || generation != _viewGeneration) return null;
      final request = _controller.loadFromNetwork(
        weekNum: weekNum,
        yearTerm: yearTerm,
        updateWidgetPins: updateWidgetPins,
        waitForSideEffects: false,
        trigger: fromInitialBoot
            ? 'schedule_initial_load'
            : 'schedule_manual_refresh',
      );

      selection = _controller.selectionVersion;
      final data = await request;
      if (!mounted ||
          generation != _viewGeneration ||
          selection != _controller.selectionVersion) {
        return null;
      }
      final receivedAt = DateTime.now();
      _schoolTodayReceivedAt = receivedAt;
      _schoolTodayDate = null;
      for (final day in data.weekDayList ?? const <WeekDayItem>[]) {
        if (day.today != true) continue;
        _schoolTodayDate = ScheduleDate.tryParseWeekDate(
          day.weekDate,
          reference: receivedAt,
        );
        if (_schoolTodayDate != null) break;
      }

      _processLoadedData(
        data,
        keepCurrentSelection:
            fromInitialBoot && _userChangedWeekDuringInitialBoot,
      );
      await _loadRefreshSnapshot();
      if (!mounted || generation != _viewGeneration) return null;
      _schedulePrefetch(data);
      if (!fromInitialBoot) _scheduleAllWeeksPrefetch(data);

      if (_controller.timeInfoList == null) {
        unawaited(
          _controller.loadTimeInfoFromCacheIfAny().then((loaded) {
            if (loaded) _setState(() {});
          }),
        );
        unawaited(
          _controller.refreshTimeInfoIfEnabled().then((changed) {
            if (changed) _setState(() {});
          }),
        );
      }
      return data;
    } catch (e, stackTrace) {
      if (e is DioException && e.type == DioExceptionType.cancel) {
        cancelled = true;
        return null;
      }
      if (!mounted ||
          generation != _viewGeneration ||
          (selection != null && selection != _controller.selectionVersion)) {
        return null;
      }
      AppLogger.I.logOperationOutcome(
        'ClassSchedule',
        'Failed to load schedule',
        outcome: 'failed',
        error: e,
        stackTrace: stackTrace,
        fields: {
          'stage': 'schedule_page_load',
          'trigger': fromInitialBoot
              ? 'schedule_initial_load'
              : 'schedule_manual_refresh',
        },
      );
      _setState(() {
        final text = e.toString().toLowerCase();
        _error =
            text.contains('login') ||
                text.contains('credential') ||
                text.contains('凭证') ||
                text.contains('鉴权')
            ? '登录凭证已失效，请重新登录后加载课表。'
            : '无法加载课表，请检查网络后重试。';
      });
      return null;
    } finally {
      if (!cancelled &&
          mounted &&
          generation == _viewGeneration &&
          (selection == null || selection == _controller.selectionVersion)) {
        _setState(() {
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadRefreshSnapshot() async {
    final generation = _viewGeneration;
    final userId = _controller.userId;
    if (userId == null || userId.trim().isEmpty) {
      await _controller.loadCredentials();
    }
    final resolvedUserId = _controller.userId;
    if (resolvedUserId == null || resolvedUserId.trim().isEmpty) return;
    final snapshot = await ScheduleRefreshState.load(resolvedUserId);
    if (!mounted ||
        generation != _viewGeneration ||
        resolvedUserId != _controller.userId) {
      return;
    }
    _setState(() {
      _lastSuccessfulRefreshAt = snapshot.lastSuccessfulRefreshAt;
    });
  }

  void _schedulePrefetch(ScheduleData currentData) {
    if (_weekPageScrolling) return;
    _controller.schedulePrefetch(currentData, () {
      if (!_weekPageScrolling) _setState(() {});
    });
  }

  Future<void> _ensureWeekLoaded(String weekNum, String yearTerm) async {
    final generation = _viewGeneration;
    final account = _controller.userId;
    final wInt = int.tryParse(weekNum) ?? 0;
    final failureKey = (yearTerm, wInt);
    _setState(() => _failedWeeks.remove(failureKey));
    var success = false;
    try {
      success = await _controller.ensureWeekLoaded(
        weekNum,
        yearTerm,
        updateLastViewed: true,
      );
    } catch (error, stackTrace) {
      AppLogger.I.error(
        'ClassSchedule',
        'Failed to load selected week',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (!mounted ||
        generation != _viewGeneration ||
        account != _controller.userId ||
        _currentTerm != yearTerm ||
        _weekList?[_currentWeekIndex] != weekNum) {
      return;
    }
    if (_weekCache[wInt] case final data?) {
      _setState(() {
        _failedWeeks.remove(failureKey);
        _currentScheduleData = data;
      });
      _schedulePrefetch(data);
      final calendar = _academicCalendar;
      if (calendar != null) {
        unawaited(_ensureCalendarSourceWeeks(calendar, data));
      }
    } else {
      _setState(() {
        if (!success) _failedWeeks.add(failureKey);
      });
    }
  }

  Future<void> _loadPreferences() async {
    await _settingsManager.load();
    if (!mounted) return;
    _setState(() {});
  }
}
