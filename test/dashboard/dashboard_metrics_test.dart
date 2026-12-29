import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pronto_chat/models/audit_entry.dart';
import 'package:pronto_chat/models/dashboard_metrics_models.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/providers/dashboard/dashboard_providers.dart';
import 'package:pronto_chat/providers/firm/providers.dart';
import 'package:pronto_chat/screens/admin/tabs/dashboard_tab.dart';
import 'package:pronto_chat/services/admin_metrics_invalidator.dart';
import 'package:pronto_chat/services/dashboard_metrics_repository.dart';
import 'package:pronto_chat/theme/pronto_palette_engine.dart';
import 'package:pronto_chat/theme/pronto_tokens.dart';

class FakeDashboardMetricsRepository extends DashboardMetricsRepository {
  int fetchCalls = 0;
  Object? nextError;

  HeadlineKpiData kpis = const HeadlineKpiData(
    totalStaff: 4,
    activeStaff: 3,
    pendingStaff: 1,
    invitedStaff: 1,
    revokedStaff: 0,
    activeDelta: 2,
    pendingDelta: 1,
    revokedDelta: 0,
  );

  List<DepartmentHeadcountItem> departments = const [
    DepartmentHeadcountItem(deptId: 'eng', name: 'Engineering', count: 2),
  ];

  int activeDepartmentsCount = 1;

  @override
  Future<HeadlineKpiData> fetchHeadlineKpis(String firmId) async {
    fetchCalls++;
    if (nextError != null) {
      final err = nextError!;
      throw err;
    }
    return kpis;
  }

  @override
  Future<SeatUsageData> fetchSeatUsage(
    Firm firm, {
    int? precomputedActive,
    int? precomputedInvited,
  }) async {
    final active = precomputedActive ?? kpis.activeStaff;
    final invited = precomputedInvited ?? kpis.invitedStaff;
    return SeatUsageData(
      storedSeatCount: firm.seatCount,
      seatLimit: firm.seatLimit,
      trueSeatCount: active + invited,
      isOutOfSync: (active + invited) != firm.seatCount,
    );
  }

  @override
  Future<OnboardingFunnelData> fetchOnboardingFunnel(String firmId) async {
    return OnboardingFunnelData(
      totalInvited: 3,
      codePending: kpis.invitedStaff,
      joined: 2,
      expired: 0,
      conversionRate: 66.7,
    );
  }

  @override
  Future<DepartmentBreakdownData> fetchDepartmentBreakdown(
    String firmId, {
    int? precomputedActiveStaff,
  }) async {
    final activeTotal = precomputedActiveStaff ?? kpis.activeStaff;
    final assigned = departments.fold<int>(0, (a, d) => a + d.count);
    return DepartmentBreakdownData(
      departments: departments,
      unassignedCount: (activeTotal - assigned).clamp(0, activeTotal),
    );
  }

  @override
  Future<RoleDistributionData> fetchRoleDistribution(String firmId) async {
    return RoleDistributionData(
      adminCount: 1,
      leadCount: 1,
      employeeCount: (kpis.activeStaff - 2).clamp(0, kpis.activeStaff),
    );
  }

  @override
  Future<JoinsOverTimeData> fetchJoinsOverTime(
    String firmId, {
    int weeks = 8,
    int? precomputedActiveStaff,
  }) async {
    final start = DashboardMetricsRepository.getStartOfWeekLocal(DateTime.now());
    return JoinsOverTimeData(
      requestedWeeks: weeks,
      weeklyBuckets: [
        WeeklyJoinBucket(
          weekStart: start,
          weekEnd: start.add(const Duration(days: 7)),
          count: kpis.activeDelta,
        ),
      ],
      excludedNoJoinDateCount: 0,
    );
  }

  @override
  Future<GroupsOverviewData> fetchGroupsOverview(String firmId) async {
    return GroupsOverviewData(
      activeDepartments: activeDepartmentsCount,
      archivedDepartments: 0,
      activeProjects: 1,
      archivedProjects: 0,
    );
  }

  @override
  Future<NoticesOversightData> fetchNoticesOversight(
    String firmId, {
    int? activeMembersCount,
  }) async {
    return NoticesOversightData(
      publishedCount: 2,
      urgentCount: 1,
      policyCount: 1,
      latestPolicyNoticeId: 'pol_1',
      latestPolicyAuthor: 'Admin',
      latestPolicyVersion: 1,
      latestPolicyAckCount: 2,
      latestPolicyAudienceCount: 2,
      latestPolicyAckRate: 100.0,
      activeMembersCount: activeMembersCount ?? kpis.activeStaff,
    );
  }

  @override
  Future<PresenceEngagementData> fetchPresenceEngagement(
    String firmId,
    bool showLastSeen,
  ) async {
    if (!showLastSeen) {
      return const PresenceEngagementData(
        activeInLast7Days: null,
        isPrivacyDisabled: true,
      );
    }
    return PresenceEngagementData(
      activeInLast7Days: kpis.activeStaff,
      isPrivacyDisabled: false,
    );
  }

  @override
  Future<List<AuditEntry>> fetchRecentActivity(
    String firmId, {
    int limit = 10,
  }) async {
    return const [];
  }

  @override
  Future<List<NeedsAttentionItem>> fetchNeedsAttention(
    String firmId, {
    List<DepartmentHeadcountItem>? deptHeadcounts,
  }) async {
    return const [];
  }
}

void main() {
  group('Dashboard Metrics - Monday 00:00:00 Local Calculations', () {
    test('Correctly computes Monday 00:00:00 when given a Wednesday afternoon', () {
      final wednesday = DateTime(2026, 10, 21, 14, 35, 20);
      final monday = DashboardMetricsRepository.getStartOfWeekLocal(wednesday);

      expect(monday.year, equals(2026));
      expect(monday.month, equals(10));
      expect(monday.day, equals(19));
      expect(monday.hour, equals(0));
      expect(monday.minute, equals(0));
      expect(monday.second, equals(0));
      expect(monday.weekday, equals(DateTime.monday));
    });

    test('Correctly computes Monday 00:00:00 when given Monday morning', () {
      final mondayMorning = DateTime(2026, 10, 19, 9, 15, 0);
      final monday = DashboardMetricsRepository.getStartOfWeekLocal(mondayMorning);

      expect(monday.day, equals(19));
      expect(monday.hour, equals(0));
      expect(monday.minute, equals(0));
      expect(monday.second, equals(0));
    });

    test('Correctly computes Monday 00:00:00 when given Sunday evening', () {
      final sunday = DateTime(2026, 10, 25, 23, 59, 59);
      final monday = DashboardMetricsRepository.getStartOfWeekLocal(sunday);

      expect(monday.day, equals(19));
      expect(monday.hour, equals(0));
      expect(monday.minute, equals(0));
      expect(monday.second, equals(0));
    });
  });

  group('Dashboard Metrics - Onboarding Status Parity & Models', () {
    test('Unifies Pending definition with OnboardingTab and tracks invitedStaff separately for seats', () {
      const activeMembers = 40;
      const pendingMembers = 5;
      const revokedMembers = 3;
      const invitedPreApproved = 10;

      final pendingTotal = pendingMembers + invitedPreApproved;
      final totalStaff = activeMembers + pendingTotal + revokedMembers;

      final kpis = HeadlineKpiData(
        totalStaff: totalStaff,
        activeStaff: activeMembers,
        pendingStaff: pendingTotal,
        invitedStaff: invitedPreApproved,
        revokedStaff: revokedMembers,
        activeDelta: 2,
        pendingDelta: 1,
        revokedDelta: 0,
      );

      expect(kpis.totalStaff, equals(58));
      expect(kpis.activeStaff, equals(40));
      expect(kpis.pendingStaff, equals(15));
      expect(kpis.invitedStaff, equals(10));
      expect(kpis.revokedStaff, equals(3));
    });

    test('NoticesOversightData prefers targeted audienceCount over total activeMembersCount', () {
      const deptPolicy = NoticesOversightData(
        publishedCount: 3,
        urgentCount: 0,
        policyCount: 1,
        latestPolicyAckCount: 4,
        activeMembersCount: 20,
        latestPolicyAudienceCount: 5,
      );
      expect(deptPolicy.effectivePolicyDenominator, equals(5));

      const firmWidePolicy = NoticesOversightData(
        publishedCount: 3,
        urgentCount: 0,
        policyCount: 1,
        latestPolicyAckCount: 12,
        activeMembersCount: 20,
      );
      expect(firmWidePolicy.effectivePolicyDenominator, equals(20));
    });

    test('SeatUsageData & DepartmentBreakdownData compute ratios and unassigned counts', () {
      const seatData = SeatUsageData(
        storedSeatCount: 30,
        seatLimit: 50,
        trueSeatCount: 35,
        isOutOfSync: true,
      );
      expect(seatData.ratio, closeTo(0.70, 0.001));
      expect(seatData.remainingSeats, equals(15));

      final breakdown = DepartmentBreakdownData(
        departments: const [
          DepartmentHeadcountItem(deptId: 'd1', name: 'Engineering', count: 20),
          DepartmentHeadcountItem(deptId: 'd2', name: 'Marketing', count: 15),
        ],
        unassignedCount: 7,
      );
      expect(breakdown.unassignedCount, equals(7));
      expect(breakdown.hasData, isTrue);
    });
  });

  group('Task 1 - Auth/Firm Gate, Error Propagation, & Live Mutation Refresh', () {
    test('isMissingIndexError detects both FirebaseException and Flutter Web FirebaseError strings', () {
      expect(
        DashboardMetricsRepository.isMissingIndexError(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'failed-precondition',
            message: 'The query requires an index.',
          ),
        ),
        isTrue,
      );
      expect(
        DashboardMetricsRepository.isMissingIndexError(
          'FirebaseError: [code=failed-precondition]: The query requires an index. You can create it here: https://console.firebase.google.com/...',
        ),
        isTrue,
      );
      expect(
        DashboardMetricsRepository.isMissingIndexError(
          'FirebaseError: [code=permission-denied]: Missing or insufficient permissions.',
        ),
        isFalse,
      );
    });

    test('Waits for both Auth UID and Firm ID before querying Firestore', () async {
      final fakeRepo = FakeDashboardMetricsRepository();
      String? activeUid;
      final firmProvider = StateProvider<Firm?>((ref) => null);

      final container = ProviderContainer(
        overrides: [
          dashboardMetricsRepositoryProvider.overrideWithValue(fakeRepo),
          dashboardAuthUidResolverProvider.overrideWithValue(() => activeUid),
          currentFirmProvider.overrideWith((ref) => ref.watch(firmProvider)),
          firmErrorProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);

      // 1. Neither Auth nor Firm resolved yet -> stays in loading, 0 queries fired
      expect(container.read(dashboardMetricsProvider).isLoading, isTrue);
      expect(fakeRepo.fetchCalls, equals(0));

      // 2. Auth resolves, Firm still null -> still 0 queries fired
      activeUid = 'admin_uid_1';
      container.read(dashboardMetricsProvider.notifier).onContextChanged();
      expect(container.read(dashboardMetricsProvider).isLoading, isTrue);
      expect(fakeRepo.fetchCalls, equals(0));

      // 3. Firm resolves -> triggers coordinated fetch immediately
      container.read(firmProvider.notifier).state = Firm(
        firmId: 'firm_alpha',
        name: 'Alpha Partners',
        primaryColor: '#2563EB',
        seatLimit: 20,
        seatCount: 4,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final state = container.read(dashboardMetricsProvider);
      expect(fakeRepo.fetchCalls, equals(1));
      expect(state.hasValue, isTrue);
      expect(state.value!.headlineKpis.totalStaff, equals(4));
      // True seats = active(3) + invited(1) = 4 (does not double-count pendingMembers)
      expect(state.value!.seatUsage.trueSeatCount, equals(4));
    });

    test('Propagates Firestore errors instead of fake zeros and recovers on Retry', () async {
      final fakeRepo = FakeDashboardMetricsRepository()
        ..nextError = FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: 'Missing or insufficient permissions.',
        );

      final firm = Firm(
        firmId: 'firm_beta',
        name: 'Beta Corp',
        primaryColor: '#10B981',
        seatLimit: 20,
        seatCount: 4,
      );

      final container = ProviderContainer(
        overrides: [
          dashboardMetricsRepositoryProvider.overrideWithValue(fakeRepo),
          dashboardAuthUidResolverProvider.overrideWithValue(() => 'admin_uid_2'),
          currentFirmProvider.overrideWithValue(firm),
          firmErrorProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);

      container.read(dashboardMetricsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final errorState = container.read(dashboardMetricsProvider);
      expect(errorState.hasError, isTrue);
      expect(errorState.error.toString(), contains('Permission denied'));

      // Clear error and retry -> transitions cleanly to live data
      fakeRepo.nextError = null;
      await container
          .read(dashboardMetricsProvider.notifier)
          .refreshDashboard(force: true);

      final recovered = container.read(dashboardMetricsProvider);
      expect(recovered.hasValue, isTrue);
      expect(recovered.value!.headlineKpis.activeStaff, equals(3));
    });

    testWidgets('DashboardTab updates cards when a user or department is added and omits invented trial expiry placeholder', (tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeRepo = FakeDashboardMetricsRepository();
      final firm = Firm(
        firmId: 'firm_gamma',
        name: 'Gamma Legal',
        primaryColor: '#2563EB',
        seatLimit: 20,
        seatCount: 4,
      );
      final spec = ProntoPaletteEngine.build(
        seedColor: const Color(0xFF2563EB),
        themeId: ProntoThemeId.calm,
        brightness: Brightness.light,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dashboardMetricsRepositoryProvider.overrideWithValue(fakeRepo),
            dashboardAuthUidResolverProvider.overrideWithValue(() => 'admin_uid_3'),
            currentFirmProvider.overrideWithValue(firm),
            firmErrorProvider.overrideWithValue(null),
          ],
          child: MaterialApp(
            theme: spec.themeData.copyWith(
              // Disable animations via MediaQuery below for instant assertions
            ),
            home: const MediaQuery(
              data: MediaQueryData(
                size: Size(1440, 960),
                disableAnimations: true,
              ),
              child: Scaffold(body: DashboardTab()),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verify initial live counts and absence of invented 'Expires: –' placeholder
      expect(find.text('Gamma Legal'), findsOneWidget);
      expect(find.text('4 / 20 Seats Used'), findsOneWidget);
      expect(find.text('1 active'), findsWidgets);
      expect(find.text('Expires: –'), findsNothing);

      // Simulate adding 2 users and 1 new department, then bumping AdminMetricsInvalidator
      fakeRepo.kpis = const HeadlineKpiData(
        totalStaff: 6,
        activeStaff: 5,
        pendingStaff: 1,
        invitedStaff: 1,
        revokedStaff: 0,
        activeDelta: 4,
        pendingDelta: 1,
        revokedDelta: 0,
      );
      fakeRepo.departments = const [
        DepartmentHeadcountItem(deptId: 'eng', name: 'Engineering', count: 3),
        DepartmentHeadcountItem(deptId: 'ops', name: 'Operations', count: 2),
      ];
      fakeRepo.activeDepartmentsCount = 2;

      AdminMetricsInvalidator.bump();
      await tester.pumpAndSettle();

      // Cards immediately reflect updated user & department counts
      expect(find.text('6 / 20 Seats Used'), findsOneWidget);
      expect(find.text('2 active'), findsOneWidget);
      expect(find.text('Operations'), findsOneWidget);
    });
  });
}
