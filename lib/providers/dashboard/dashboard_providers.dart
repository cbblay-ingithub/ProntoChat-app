import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/audit_entry.dart';
import '../../models/dashboard_metrics_models.dart';
import '../../models/firm.dart';
import '../../services/admin_metrics_invalidator.dart';
import '../../services/dashboard_metrics_repository.dart';
import '../firm/providers.dart';

/// Complete bundle of all dashboard metrics loaded in a single coordinated query pass.
class DashboardBundle {
  final HeadlineKpiData headlineKpis;
  final SeatUsageData seatUsage;
  final OnboardingFunnelData funnel;
  final DepartmentBreakdownData departmentBreakdown;
  final RoleDistributionData roleDistribution;
  final JoinsOverTimeData joinsOverTime;
  final GroupsOverviewData groupsOverview;
  final List<NeedsAttentionItem> needsAttention;
  final NoticesOversightData noticesOversight;
  final PresenceEngagementData presenceEngagement;
  final List<AuditEntry> recentActivity;
  final DateTime lastFetched;

  const DashboardBundle({
    required this.headlineKpis,
    required this.seatUsage,
    required this.funnel,
    required this.departmentBreakdown,
    required this.roleDistribution,
    required this.joinsOverTime,
    required this.groupsOverview,
    required this.needsAttention,
    required this.noticesOversight,
    required this.presenceEngagement,
    required this.recentActivity,
    required this.lastFetched,
  });

  bool get isStale =>
      DateTime.now().difference(lastFetched) > const Duration(minutes: 5);
}

/// Selected time horizon for the Joins Over Time chart (4, 8, or 12 weeks)
final joinsTimeframeWeeksProvider = StateProvider<int>((ref) => 8);

/// Overridable repository provider for deterministic unit/widget testing.
final dashboardMetricsRepositoryProvider =
    Provider<DashboardMetricsRepository>((ref) {
  return DashboardMetricsRepository.instance;
});

/// Overridable current-UID resolver so tests need not initialize FirebaseAuth.
final dashboardAuthUidResolverProvider = Provider<String? Function()>((ref) {
  return () {
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  };
});

/// State notifier managing dashboard data loading, strict auth + firm gating,
/// focus/tab-return refresh, cross-tab mutation invalidation, and bounded timeouts.
class DashboardMetricsNotifier
    extends StateNotifier<AsyncValue<DashboardBundle>> {
  final Ref _ref;
  final DashboardMetricsRepository _repo;
  final String? Function() _resolveUid;
  final Duration resolutionTimeout;

  DateTime? _lastRefreshAttempt;
  Timer? _resolutionTimer;
  bool _isDirty = false;
  bool _isFetching = false;

  static const Duration _manualThrottleInterval = Duration(seconds: 10);
  static const Duration _focusMinInterval = Duration(seconds: 15);
  static const Duration _cacheTtl = Duration(minutes: 5);

  DashboardMetricsNotifier(
    this._ref, {
    required DashboardMetricsRepository repository,
    required String? Function() resolveUid,
    this.resolutionTimeout = const Duration(seconds: 15),
  })  : _repo = repository,
        _resolveUid = resolveUid,
        super(const AsyncValue.loading()) {
    AdminMetricsInvalidator.revision.addListener(_onMutationInvalidated);
    _scheduleOrLoad();
  }

  @override
  void dispose() {
    _resolutionTimer?.cancel();
    AdminMetricsInvalidator.revision.removeListener(_onMutationInvalidated);
    super.dispose();
  }

  void _onMutationInvalidated() {
    _isDirty = true;
    final firm = _ref.read(currentFirmProvider);
    final uid = _resolveUid();
    if (mounted &&
        !_isFetching &&
        uid != null &&
        uid.isNotEmpty &&
        firm != null &&
        firm.firmId.isNotEmpty) {
      loadDashboard(force: true);
    }
  }

  /// Marks cached metrics stale so the next focus or load fetches fresh counts.
  void markDirty() {
    _isDirty = true;
  }

  /// Called when Auth or Firm providers update. Never queries until both are resolved.
  void onContextChanged() {
    _scheduleOrLoad(force: true);
  }

  void _scheduleOrLoad({bool force = false}) {
    final uid = _resolveUid();
    final firm = _ref.read(currentFirmProvider);
    final firmError = _ref.read(firmErrorProvider);

    if (firmError != null && firmError.isNotEmpty && firm == null) {
      _resolutionTimer?.cancel();
      state = AsyncValue.error(firmError, StackTrace.current);
      return;
    }

    if (uid == null || uid.isEmpty || firm == null || firm.firmId.isEmpty) {
      // Wait for auth and firm ID to resolve; guard against endless spinner with timeout.
      if (state is! AsyncData) {
        state = const AsyncValue.loading();
      }
      _resolutionTimer ??= Timer(resolutionTimeout, () {
        _resolutionTimer = null;
        if (!mounted) return;
        final latestUid = _resolveUid();
        final latestFirm = _ref.read(currentFirmProvider);
        if (latestUid == null || latestUid.isEmpty) {
          state = AsyncValue.error(
            'Your authentication session has not resolved. Please sign in again or retry.',
            StackTrace.current,
          );
        } else if (latestFirm == null || latestFirm.firmId.isEmpty) {
          state = AsyncValue.error(
            'Workspace context could not be loaded. Check your connection and tap Retry.',
            StackTrace.current,
          );
        }
      });
      return;
    }

    _resolutionTimer?.cancel();
    _resolutionTimer = null;
    loadDashboard(force: force);
  }

  /// Called whenever the Dashboard tab or browser window regains focus.
  Future<void> onViewFocused() async {
    final uid = _resolveUid();
    final firm = _ref.read(currentFirmProvider);
    if (uid == null || uid.isEmpty || firm == null || firm.firmId.isEmpty) {
      _scheduleOrLoad();
      return;
    }

    final currentVal = state.asData?.value;
    final now = DateTime.now();
    if (_isDirty ||
        state is AsyncError ||
        currentVal == null ||
        now.difference(currentVal.lastFetched) >= _focusMinInterval) {
      await loadDashboard(force: true);
    }
  }

  /// Initial load or periodic refresh adhering to 5-minute TTL unless forced or dirty.
  Future<void> loadDashboard({bool force = false}) async {
    if (_isFetching) return;
    final uid = _resolveUid();
    final firm = _ref.read(currentFirmProvider);
    if (uid == null || uid.isEmpty || firm == null || firm.firmId.isEmpty) {
      _scheduleOrLoad();
      return;
    }

    final currentVal = state.asData?.value;
    final now = DateTime.now();

    if (!force &&
        !_isDirty &&
        currentVal != null &&
        now.difference(currentVal.lastFetched) < _cacheTtl) {
      return;
    }

    await _executeFetch(firm, now);
  }

  /// Manual refresh callable by the user (pull-to-refresh or header refresh button).
  Future<bool> refreshDashboard({bool force = false}) async {
    final now = DateTime.now();
    if (!force &&
        !_isDirty &&
        _lastRefreshAttempt != null &&
        now.difference(_lastRefreshAttempt!) < _manualThrottleInterval) {
      debugPrint('[DashboardMetrics] Refresh throttled.');
      return false;
    }

    _lastRefreshAttempt = now;
    final uid = _resolveUid();
    final firm = _ref.read(currentFirmProvider);
    if (uid == null || uid.isEmpty || firm == null || firm.firmId.isEmpty) {
      // Attempt to reload firm membership context on retry
      final memberDoc = _ref.read(myMembershipStreamProvider).value;
      final memberFirmId = memberDoc?.data()?['firmId'] as String?;
      if (memberFirmId != null && memberFirmId.isNotEmpty) {
        await _ref.read(firmNotifierProvider.notifier).loadFirm(memberFirmId);
      }
      final resolvedFirm = _ref.read(currentFirmProvider);
      if (uid == null ||
          uid.isEmpty ||
          resolvedFirm == null ||
          resolvedFirm.firmId.isEmpty) {
        _resolutionTimer?.cancel();
        _resolutionTimer = null;
        _scheduleOrLoad(force: true);
        return false;
      }
      await _executeFetch(resolvedFirm, now);
      return true;
    }

    await _executeFetch(firm, now);
    return true;
  }

  Future<void> _executeFetch(Firm firm, DateTime fetchTime) async {
    if (_isFetching) return;
    _isFetching = true;
    final hadData = state.asData?.value != null;
    if (!hadData) {
      state = const AsyncValue.loading();
    }

    final weeks = _ref.read(joinsTimeframeWeeksProvider);

    try {
      // 1. Fetch Headline KPIs first (provides active & invited counts for reuse)
      final kpis = await _repo.fetchHeadlineKpis(firm.firmId);

      // 2. Parallelize remaining firm-scoped metrics using precomputed counts
      final results = await Future.wait([
        _repo.fetchSeatUsage(
          firm,
          precomputedActive: kpis.activeStaff,
          precomputedInvited: kpis.invitedStaff,
        ),
        _repo.fetchOnboardingFunnel(firm.firmId),
        _repo.fetchDepartmentBreakdown(
          firm.firmId,
          precomputedActiveStaff: kpis.activeStaff,
        ),
        _repo.fetchRoleDistribution(firm.firmId),
        _repo.fetchJoinsOverTime(
          firm.firmId,
          weeks: weeks,
          precomputedActiveStaff: kpis.activeStaff,
        ),
        _repo.fetchGroupsOverview(firm.firmId),
        _repo.fetchNoticesOversight(
          firm.firmId,
          activeMembersCount: kpis.activeStaff,
        ),
        _repo.fetchPresenceEngagement(firm.firmId, firm.showLastSeen),
        _repo.fetchRecentActivity(firm.firmId, limit: 10),
      ]);

      final seatUsage = results[0] as SeatUsageData;
      final funnel = results[1] as OnboardingFunnelData;
      final deptBreakdown = results[2] as DepartmentBreakdownData;
      final roleDist = results[3] as RoleDistributionData;
      final joins = results[4] as JoinsOverTimeData;
      final groups = results[5] as GroupsOverviewData;
      final notices = results[6] as NoticesOversightData;
      final presence = results[7] as PresenceEngagementData;
      final recentActivity = results[8] as List<AuditEntry>;

      // 3. Needs Attention reuses department headcounts from breakdown
      final attentionItems = await _repo.fetchNeedsAttention(
        firm.firmId,
        deptHeadcounts: deptBreakdown.departments,
      );

      _isDirty = false;
      if (!mounted) return;
      state = AsyncValue.data(
        DashboardBundle(
          headlineKpis: kpis,
          seatUsage: seatUsage,
          funnel: funnel,
          departmentBreakdown: deptBreakdown,
          roleDistribution: roleDist,
          joinsOverTime: joins,
          groupsOverview: groups,
          needsAttention: attentionItems,
          noticesOversight: notices,
          presenceEngagement: presence,
          recentActivity: recentActivity,
          lastFetched: fetchTime,
        ),
      );
    } catch (e, st) {
      debugPrint('[DashboardMetrics] Failed to load dashboard metrics: $e');
      if (!mounted) return;
      state = AsyncValue.error(_humanizeError(e), st);
    } finally {
      _isFetching = false;
    }
  }

  static String _humanizeError(Object error) {
    if (error is TimeoutException) {
      return 'Timed out while loading firm metrics. Please check your connection and tap Retry.';
    }
    final raw = error.toString();
    final lower = raw.toLowerCase();
    if ((error is FirebaseException && error.code == 'permission-denied') ||
        lower.contains('permission-denied') ||
        lower.contains('permission_denied')) {
      return 'Permission denied while reading workspace metrics. Verify your admin membership and deployed Firestore rules.';
    }
    if (DashboardMetricsRepository.isMissingIndexError(error)) {
      return 'A required Firestore index is missing or still building. Deploy firestore.indexes.json and retry.';
    }
    if ((error is FirebaseException && error.code == 'unavailable') ||
        lower.contains('code=unavailable')) {
      return 'Firestore is temporarily unreachable. Check your internet connection and tap Retry.';
    }
    if (error is FirebaseException) {
      return error.message ?? 'Firestore error (${error.code}).';
    }
    return raw;
  }

  /// Update the weeks timeframe for joins chart and re-fetch joins slice
  Future<void> setJoinsWeeks(int weeks) async {
    _ref.read(joinsTimeframeWeeksProvider.notifier).state = weeks;
    final firm = _ref.read(currentFirmProvider);
    final currentVal = state.asData?.value;
    if (firm == null || firm.firmId.isEmpty || currentVal == null) return;

    try {
      final updatedJoins = await _repo.fetchJoinsOverTime(
        firm.firmId,
        weeks: weeks,
        precomputedActiveStaff: currentVal.headlineKpis.activeStaff,
      );
      if (!mounted) return;
      state = AsyncValue.data(
        DashboardBundle(
          headlineKpis: currentVal.headlineKpis,
          seatUsage: currentVal.seatUsage,
          funnel: currentVal.funnel,
          departmentBreakdown: currentVal.departmentBreakdown,
          roleDistribution: currentVal.roleDistribution,
          joinsOverTime: updatedJoins,
          groupsOverview: currentVal.groupsOverview,
          needsAttention: currentVal.needsAttention,
          noticesOversight: currentVal.noticesOversight,
          presenceEngagement: currentVal.presenceEngagement,
          recentActivity: currentVal.recentActivity,
          lastFetched: currentVal.lastFetched,
        ),
      );
    } catch (e) {
      debugPrint('[DashboardMetrics] Failed to update joins timeframe: $e');
    }
  }
}

/// Primary bundle provider waiting on both Auth and Firm resolution.
final dashboardMetricsProvider = StateNotifierProvider<DashboardMetricsNotifier,
    AsyncValue<DashboardBundle>>((ref) {
  final repo = ref.watch(dashboardMetricsRepositoryProvider);
  final resolveUid = ref.watch(dashboardAuthUidResolverProvider);
  final notifier = DashboardMetricsNotifier(
    ref,
    repository: repo,
    resolveUid: resolveUid,
  );

  // React when the active firm resolves or changes (including live seatLimit / privacy updates)
  ref.listen<Firm?>(currentFirmProvider, (prev, next) {
    if (prev?.firmId != next?.firmId ||
        prev?.seatLimit != next?.seatLimit ||
        prev?.showLastSeen != next?.showLastSeen) {
      notifier.onContextChanged();
    }
  });

  // React if firm loading emits an error
  ref.listen<String?>(firmErrorProvider, (prev, next) {
    if (next != null && next != prev) {
      notifier.onContextChanged();
    }
  });

  // React when Firebase Auth user resolves on cold start
  ref.listen<AsyncValue<User?>>(firebaseUserProvider, (prev, next) {
    if (prev?.value?.uid != next.value?.uid) {
      notifier.onContextChanged();
    }
  });

  return notifier;
});

// Granular selector providers for individual dashboard components
final headlineKpisProvider = Provider<AsyncValue<HeadlineKpiData>>((ref) {
  return ref.watch(dashboardMetricsProvider).whenData((b) => b.headlineKpis);
});

final seatUsageProvider = Provider<AsyncValue<SeatUsageData>>((ref) {
  return ref.watch(dashboardMetricsProvider).whenData((b) => b.seatUsage);
});

final onboardingFunnelProvider =
    Provider<AsyncValue<OnboardingFunnelData>>((ref) {
  return ref.watch(dashboardMetricsProvider).whenData((b) => b.funnel);
});

final departmentBreakdownProvider =
    Provider<AsyncValue<DepartmentBreakdownData>>((ref) {
  return ref
      .watch(dashboardMetricsProvider)
      .whenData((b) => b.departmentBreakdown);
});

final roleDistributionProvider =
    Provider<AsyncValue<RoleDistributionData>>((ref) {
  return ref
      .watch(dashboardMetricsProvider)
      .whenData((b) => b.roleDistribution);
});

final joinsOverTimeProvider = Provider<AsyncValue<JoinsOverTimeData>>((ref) {
  return ref.watch(dashboardMetricsProvider).whenData((b) => b.joinsOverTime);
});

final groupsOverviewProvider = Provider<AsyncValue<GroupsOverviewData>>((ref) {
  return ref.watch(dashboardMetricsProvider).whenData((b) => b.groupsOverview);
});

final needsAttentionProvider =
    Provider<AsyncValue<List<NeedsAttentionItem>>>((ref) {
  return ref.watch(dashboardMetricsProvider).whenData((b) => b.needsAttention);
});

final noticesOversightProvider =
    Provider<AsyncValue<NoticesOversightData>>((ref) {
  return ref
      .watch(dashboardMetricsProvider)
      .whenData((b) => b.noticesOversight);
});

final presenceEngagementProvider =
    Provider<AsyncValue<PresenceEngagementData>>((ref) {
  return ref
      .watch(dashboardMetricsProvider)
      .whenData((b) => b.presenceEngagement);
});

final recentActivityProvider = Provider<AsyncValue<List<AuditEntry>>>((ref) {
  return ref.watch(dashboardMetricsProvider).whenData((b) => b.recentActivity);
});
