import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../models/audit_entry.dart';
import '../models/dashboard_metrics_models.dart';
import '../models/firm.dart';

/// Single source of truth repository for all Firestore metrics on the Admin Dashboard.
///
/// Uses server-side `count()` aggregations as primary queries and automatically
/// falls back to bounded single-field-indexed firm queries when composite indexes
/// have not yet been deployed (`failed-precondition` / `requires an index`),
/// while still propagating real auth, permission, network, and timeout failures.
class DashboardMetricsRepository {
  DashboardMetricsRepository({
    FirebaseFirestore? firestore,
    this.queryTimeout = const Duration(seconds: 15),
  }) : _injectedDb = firestore;

  static final DashboardMetricsRepository instance =
      DashboardMetricsRepository();

  final FirebaseFirestore? _injectedDb;
  final Duration queryTimeout;

  FirebaseFirestore get _db => _injectedDb ?? FirebaseFirestore.instance;

  /// Helper to get Monday 00:00:00 local time for the current week
  static DateTime getStartOfWeekLocal(DateTime now) {
    final local = now.toLocal();
    final daysToSubtract = (local.weekday - DateTime.monday) % 7;
    final monday = local.subtract(Duration(days: daysToSubtract));
    return DateTime(monday.year, monday.month, monday.day, 0, 0, 0);
  }

  static void _assertValidFirmId(String firmId) {
    if (firmId.trim().isEmpty) {
      throw StateError(
        'Cannot query dashboard metrics without a resolved firmId.',
      );
    }
  }

  /// Detects missing/building composite index errors across both native
  /// [FirebaseException] and Flutter Web `FirebaseError: [code=failed-precondition]`.
  static bool isMissingIndexError(Object error) {
    if (error is FirebaseException && error.code == 'failed-precondition') {
      return true;
    }
    final lower = error.toString().toLowerCase();
    return lower.contains('failed-precondition') ||
        lower.contains('requires an index');
  }

  /// 1. Headline KPIs: Total, Active, Pending, Revoked + Weekly Deltas
  Future<HeadlineKpiData> fetchHeadlineKpis(String firmId) async {
    _assertValidFirmId(firmId);
    final membersCol =
        _db.collection('Firms').doc(firmId).collection('members');
    final preApprovedCol =
        _db.collection('Firms').doc(firmId).collection('PreApprovedStaff');
    final startOfWeekDate = getStartOfWeekLocal(DateTime.now());
    final startOfWeek = Timestamp.fromDate(startOfWeekDate);

    // A. Core base counts rely ONLY on single-field `status` indexes (never require composite indexes)
    final baseResults = await Future.wait([
      membersCol.where('status', isEqualTo: 'active').count().get(), // 0
      membersCol.where('status', isEqualTo: 'pending').count().get(), // 1
      membersCol.where('status', isEqualTo: 'revoked').count().get(), // 2
      preApprovedCol.where('status', isEqualTo: 'invited').count().get(), // 3
    ]).timeout(queryTimeout);

    final active = baseResults[0].count ?? 0;
    final pendingMembers = baseResults[1].count ?? 0;
    final revoked = baseResults[2].count ?? 0;
    final invitedPreApproved = baseResults[3].count ?? 0;

    // B. Weekly deltas: prefer composite-indexed `count()`, fall back to single-field range queries
    int activeDelta = 0;
    int pendingDelta = 0;
    int revokedDelta = 0;

    try {
      final deltaResults = await Future.wait([
        membersCol
            .where('status', isEqualTo: 'active')
            .where('joinedAt', isGreaterThanOrEqualTo: startOfWeek)
            .count()
            .get(),
        preApprovedCol
            .where('status', isEqualTo: 'invited')
            .where('invitedAt', isGreaterThanOrEqualTo: startOfWeek)
            .count()
            .get(),
        membersCol
            .where('status', isEqualTo: 'revoked')
            .where('revokedAt', isGreaterThanOrEqualTo: startOfWeek)
            .count()
            .get(),
      ]).timeout(queryTimeout);

      activeDelta = deltaResults[0].count ?? 0;
      pendingDelta = deltaResults[1].count ?? 0;
      revokedDelta = deltaResults[2].count ?? 0;
    } catch (e) {
      if (!isMissingIndexError(e)) rethrow;
      debugPrint(
        '[DashboardMetricsRepository] Composite index missing for weekly deltas; using single-field range fallback.',
      );
      final fallbackSnaps = await Future.wait([
        membersCol
            .where('joinedAt', isGreaterThanOrEqualTo: startOfWeek)
            .limit(200)
            .get(),
        preApprovedCol
            .where('invitedAt', isGreaterThanOrEqualTo: startOfWeek)
            .limit(200)
            .get(),
        membersCol
            .where('revokedAt', isGreaterThanOrEqualTo: startOfWeek)
            .limit(200)
            .get(),
      ]).timeout(queryTimeout);

      activeDelta = fallbackSnaps[0]
          .docs
          .where((d) => (d.data()['status'] ?? 'active') == 'active')
          .length;
      pendingDelta = fallbackSnaps[1]
          .docs
          .where((d) => (d.data()['status'] ?? 'invited') == 'invited')
          .length;
      revokedDelta = fallbackSnaps[2]
          .docs
          .where((d) => d.data()['status'] == 'revoked')
          .length;
    }

    final pending = pendingMembers + invitedPreApproved;
    final total = active + pending + revoked;

    return HeadlineKpiData(
      totalStaff: total,
      activeStaff: active,
      pendingStaff: pending,
      invitedStaff: invitedPreApproved,
      revokedStaff: revoked,
      activeDelta: activeDelta,
      pendingDelta: pendingDelta,
      revokedDelta: revokedDelta,
    );
  }

  /// 2. True Seat Usage vs Stored Counter
  Future<SeatUsageData> fetchSeatUsage(
    Firm firm, {
    int? precomputedActive,
    int? precomputedInvited,
  }) async {
    _assertValidFirmId(firm.firmId);
    int active = precomputedActive ?? 0;
    int invited = precomputedInvited ?? 0;

    if (precomputedActive == null || precomputedInvited == null) {
      final membersCol =
          _db.collection('Firms').doc(firm.firmId).collection('members');
      final preApprovedCol = _db
          .collection('Firms')
          .doc(firm.firmId)
          .collection('PreApprovedStaff');

      final results = await Future.wait([
        membersCol.where('status', isEqualTo: 'active').count().get(),
        preApprovedCol.where('status', isEqualTo: 'invited').count().get(),
      ]).timeout(queryTimeout);
      active = results[0].count ?? 0;
      invited = results[1].count ?? 0;
    }

    final trueSeats = active + invited;
    final isOutOfSync = trueSeats != firm.seatCount;

    return SeatUsageData(
      storedSeatCount: firm.seatCount,
      seatLimit: firm.seatLimit,
      trueSeatCount: trueSeats,
      isOutOfSync: isOutOfSync,
    );
  }

  /// 3. Onboarding Funnel (Invited -> Code Pending -> Joined + Expired)
  Future<OnboardingFunnelData> fetchOnboardingFunnel(String firmId) async {
    _assertValidFirmId(firmId);
    final preApprovedCol =
        _db.collection('Firms').doc(firmId).collection('PreApprovedStaff');
    final nowDate = DateTime.now();
    final now = Timestamp.fromDate(nowDate);

    // Single-field count() queries always work without composite indexes
    final baseCounts = await Future.wait([
      preApprovedCol.count().get(), // 0: total ever invited
      preApprovedCol
          .where('status', isEqualTo: 'joined')
          .count()
          .get(), // 1: joined
    ]).timeout(queryTimeout);

    final totalInvited = baseCounts[0].count ?? 0;
    final joined = baseCounts[1].count ?? 0;

    int codePending = 0;
    int expired = 0;

    if (totalInvited > joined) {
      try {
        final statusCounts = await Future.wait([
          preApprovedCol
              .where('status', isEqualTo: 'invited')
              .where('codeExpiresAt', isGreaterThanOrEqualTo: now)
              .count()
              .get(),
          preApprovedCol
              .where('status', isEqualTo: 'invited')
              .where('codeExpiresAt', isLessThan: now)
              .count()
              .get(),
        ]).timeout(queryTimeout);

        codePending = statusCounts[0].count ?? 0;
        expired = statusCounts[1].count ?? 0;
      } catch (e) {
        if (!isMissingIndexError(e)) rethrow;
        debugPrint(
          '[DashboardMetricsRepository] Composite index missing for PreApprovedStaff funnel; using single-field status fallback.',
        );
        final invitedSnap = await preApprovedCol
            .where('status', isEqualTo: 'invited')
            .limit(250)
            .get()
            .timeout(queryTimeout);

        for (final doc in invitedSnap.docs) {
          final rawExp = doc.data()['codeExpiresAt'];
          if (rawExp is Timestamp && !rawExp.toDate().isBefore(nowDate)) {
            codePending++;
          } else {
            expired++;
          }
        }
      }
    }

    final conversionRate =
        totalInvited > 0 ? (joined / totalInvited) * 100.0 : 0.0;

    return OnboardingFunnelData(
      totalInvited: totalInvited,
      codePending: codePending,
      joined: joined,
      expired: expired,
      conversionRate: conversionRate,
    );
  }

  /// 4. Department Headcount Breakdown (Includes Unassigned Active Staff)
  Future<DepartmentBreakdownData> fetchDepartmentBreakdown(
    String firmId, {
    int? precomputedActiveStaff,
  }) async {
    _assertValidFirmId(firmId);
    final deptsCol =
        _db.collection('Firms').doc(firmId).collection('departments');
    final membersCol =
        _db.collection('Firms').doc(firmId).collection('members');

    final deptsSnap = await deptsCol
        .where('status', isEqualTo: 'active')
        .limit(30)
        .get()
        .timeout(queryTimeout);

    final List<DepartmentHeadcountItem> items = [];
    int assignedTotal = 0;

    if (deptsSnap.docs.isNotEmpty) {
      try {
        final countFutures = deptsSnap.docs.map((doc) {
          return membersCol
              .where('departmentId', isEqualTo: doc.id)
              .where('status', isEqualTo: 'active')
              .count()
              .get();
        }).toList();

        final countResults =
            await Future.wait(countFutures).timeout(queryTimeout);

        for (int i = 0; i < deptsSnap.docs.length; i++) {
          final doc = deptsSnap.docs[i];
          final name = (doc.data()['name'] as String?) ?? 'Department';
          final count = countResults[i].count ?? 0;
          assignedTotal += count;
          items.add(
            DepartmentHeadcountItem(deptId: doc.id, name: name, count: count),
          );
        }
      } catch (e) {
        if (!isMissingIndexError(e)) rethrow;
        final activeSnap = await membersCol
            .where('status', isEqualTo: 'active')
            .limit(500)
            .get()
            .timeout(queryTimeout);
        final countsByDept = <String, int>{};
        for (final m in activeSnap.docs) {
          final dId = m.data()['departmentId'] as String?;
          if (dId != null && dId.isNotEmpty) {
            countsByDept[dId] = (countsByDept[dId] ?? 0) + 1;
          }
        }
        for (final doc in deptsSnap.docs) {
          final name = (doc.data()['name'] as String?) ?? 'Department';
          final c = countsByDept[doc.id] ?? 0;
          assignedTotal += c;
          items.add(
            DepartmentHeadcountItem(deptId: doc.id, name: name, count: c),
          );
        }
      }
    }

    int totalActive = precomputedActiveStaff ?? 0;
    if (precomputedActiveStaff == null) {
      final totalActiveSnap = await membersCol
          .where('status', isEqualTo: 'active')
          .count()
          .get()
          .timeout(queryTimeout);
      totalActive = totalActiveSnap.count ?? 0;
    }

    final unassigned = (totalActive - assignedTotal).clamp(0, totalActive);

    return DepartmentBreakdownData(
      departments: items,
      unassignedCount: unassigned,
    );
  }

  /// 5. Role Distribution (Admin/SuperAdmin, Lead, Employee among active members)
  Future<RoleDistributionData> fetchRoleDistribution(String firmId) async {
    _assertValidFirmId(firmId);
    final membersCol =
        _db.collection('Firms').doc(firmId).collection('members');

    try {
      final results = await Future.wait([
        membersCol
            .where('status', isEqualTo: 'active')
            .where('role', isEqualTo: 'admin')
            .count()
            .get(),
        membersCol
            .where('status', isEqualTo: 'active')
            .where('role', isEqualTo: 'super_admin')
            .count()
            .get(),
        membersCol
            .where('status', isEqualTo: 'active')
            .where('role', isEqualTo: 'lead')
            .count()
            .get(),
        membersCol
            .where('status', isEqualTo: 'active')
            .where('role', isEqualTo: 'employee')
            .count()
            .get(),
      ]).timeout(queryTimeout);

      return RoleDistributionData(
        adminCount: (results[0].count ?? 0) + (results[1].count ?? 0),
        leadCount: results[2].count ?? 0,
        employeeCount: results[3].count ?? 0,
      );
    } catch (e) {
      if (!isMissingIndexError(e)) rethrow;
      final activeSnap = await membersCol
          .where('status', isEqualTo: 'active')
          .limit(500)
          .get()
          .timeout(queryTimeout);
      int admins = 0;
      int leads = 0;
      int employees = 0;
      for (final d in activeSnap.docs) {
        final r = (d.data()['role'] as String? ?? 'employee').toLowerCase();
        if (r == 'admin' || r == 'super_admin') {
          admins++;
        } else if (r == 'lead') {
          leads++;
        } else {
          employees++;
        }
      }
      return RoleDistributionData(
        adminCount: admins,
        leadCount: leads,
        employeeCount: employees,
      );
    }
  }

  /// 6. Joins Over Time: New members per week (4, 8, or 12 weeks)
  Future<JoinsOverTimeData> fetchJoinsOverTime(
    String firmId, {
    int weeks = 8,
    int? precomputedActiveStaff,
  }) async {
    _assertValidFirmId(firmId);
    final membersCol =
        _db.collection('Firms').doc(firmId).collection('members');
    final now = DateTime.now();
    final startOfThisWeek = getStartOfWeekLocal(now);
    final windowStart =
        startOfThisWeek.subtract(Duration(days: (weeks - 1) * 7));

    int totalActive = precomputedActiveStaff ?? 0;
    if (precomputedActiveStaff == null) {
      final totalActiveSnap = await membersCol
          .where('status', isEqualTo: 'active')
          .count()
          .get()
          .timeout(queryTimeout);
      totalActive = totalActiveSnap.count ?? 0;
    }

    try {
      final List<WeeklyJoinBucket> buckets = [];
      final List<Future<AggregateQuerySnapshot>> countQueries = [];

      for (int i = weeks - 1; i >= 0; i--) {
        final weekStart = startOfThisWeek.subtract(Duration(days: i * 7));
        final weekEnd = weekStart.add(const Duration(days: 7));

        countQueries.add(
          membersCol
              .where('status', isEqualTo: 'active')
              .where(
                'joinedAt',
                isGreaterThanOrEqualTo: Timestamp.fromDate(weekStart),
              )
              .where('joinedAt', isLessThan: Timestamp.fromDate(weekEnd))
              .count()
              .get(),
        );
      }

      countQueries.add(
        membersCol
            .where('status', isEqualTo: 'active')
            .where('joinedAt', isLessThan: Timestamp.fromDate(windowStart))
            .count()
            .get(),
      );

      final results = await Future.wait(countQueries).timeout(queryTimeout);

      int totalInBuckets = 0;
      for (int i = 0; i < weeks; i++) {
        final weekStart =
            startOfThisWeek.subtract(Duration(days: (weeks - 1 - i) * 7));
        final weekEnd = weekStart.add(const Duration(days: 7));
        final count = results[i].count ?? 0;
        totalInBuckets += count;

        buckets.add(
          WeeklyJoinBucket(
            weekStart: weekStart,
            weekEnd: weekEnd,
            count: count,
          ),
        );
      }

      final olderCount = results[weeks].count ?? 0;
      final excluded =
          (totalActive - (totalInBuckets + olderCount)).clamp(0, totalActive);

      return JoinsOverTimeData(
        requestedWeeks: weeks,
        weeklyBuckets: buckets,
        excludedNoJoinDateCount: excluded,
      );
    } catch (e) {
      if (!isMissingIndexError(e)) rethrow;
      debugPrint(
        '[DashboardMetricsRepository] Composite index missing for JoinsOverTime; using single-field status fallback.',
      );
      final activeSnap = await membersCol
          .where('status', isEqualTo: 'active')
          .limit(500)
          .get()
          .timeout(queryTimeout);

      final counts = List<int>.filled(weeks, 0);
      int olderCount = 0;
      final windowEnd = startOfThisWeek.add(const Duration(days: 7));

      for (final doc in activeSnap.docs) {
        final rawJoined = doc.data()['joinedAt'];
        if (rawJoined is! Timestamp) continue;
        final joinedDate = rawJoined.toDate().toLocal();
        if (joinedDate.isBefore(windowStart)) {
          olderCount++;
          continue;
        }
        if (!joinedDate.isBefore(windowEnd)) continue;
        final bucketIdx =
            joinedDate.difference(windowStart).inDays ~/ 7;
        if (bucketIdx >= 0 && bucketIdx < weeks) {
          counts[bucketIdx]++;
        }
      }

      final buckets = <WeeklyJoinBucket>[];
      int totalInBuckets = 0;
      for (int i = 0; i < weeks; i++) {
        final weekStart =
            startOfThisWeek.subtract(Duration(days: (weeks - 1 - i) * 7));
        final weekEnd = weekStart.add(const Duration(days: 7));
        totalInBuckets += counts[i];
        buckets.add(
          WeeklyJoinBucket(
            weekStart: weekStart,
            weekEnd: weekEnd,
            count: counts[i],
          ),
        );
      }

      final excluded =
          (totalActive - (totalInBuckets + olderCount)).clamp(0, totalActive);

      return JoinsOverTimeData(
        requestedWeeks: weeks,
        weeklyBuckets: buckets,
        excludedNoJoinDateCount: excluded,
      );
    }
  }

  /// 7. Groups Overview (Active & Archived Departments and Projects)
  /// Single-field `status` queries only — never requires composite indexes
  /// and never reads `conversations` or department messages.
  Future<GroupsOverviewData> fetchGroupsOverview(String firmId) async {
    _assertValidFirmId(firmId);
    final deptsCol =
        _db.collection('Firms').doc(firmId).collection('departments');
    final projectsCol =
        _db.collection('Firms').doc(firmId).collection('projects');

    final results = await Future.wait([
      deptsCol.where('status', isEqualTo: 'active').count().get(),
      deptsCol.where('status', isEqualTo: 'archived').count().get(),
      projectsCol.where('status', isEqualTo: 'active').count().get(),
      projectsCol.where('status', isEqualTo: 'archived').count().get(),
    ]).timeout(queryTimeout);

    return GroupsOverviewData(
      activeDepartments: results[0].count ?? 0,
      archivedDepartments: results[1].count ?? 0,
      activeProjects: results[2].count ?? 0,
      archivedProjects: results[3].count ?? 0,
    );
  }

  /// 8. Needs Attention Panel Items
  Future<List<NeedsAttentionItem>> fetchNeedsAttention(
    String firmId, {
    List<DepartmentHeadcountItem>? deptHeadcounts,
  }) async {
    _assertValidFirmId(firmId);
    final List<NeedsAttentionItem> items = [];
    final preApprovedCol =
        _db.collection('Firms').doc(firmId).collection('PreApprovedStaff');
    final deptsCol =
        _db.collection('Firms').doc(firmId).collection('departments');
    final projectsCol =
        _db.collection('Firms').doc(firmId).collection('projects');
    final membersCol =
        _db.collection('Firms').doc(firmId).collection('members');

    final now = DateTime.now();
    final soonCutoff = now.add(const Duration(minutes: 5));
    final staleCutoff = now.subtract(const Duration(days: 7));

    // Fetch active departments & projects via single-field `status` index
    final groupSnapshots = await Future.wait([
      deptsCol.where('status', isEqualTo: 'active').limit(15).get(),
      projectsCol.where('status', isEqualTo: 'active').limit(15).get(),
    ]).timeout(queryTimeout);

    final deptsSnap = groupSnapshots[0];
    final activeProjectsSnap = groupSnapshots[1];

    // Expiring & stale invites: prefer composite-indexed queries, fall back to single-field `status == 'invited'`
    try {
      final inviteSnaps = await Future.wait([
        preApprovedCol
            .where('status', isEqualTo: 'invited')
            .where('codeExpiresAt', isGreaterThan: Timestamp.fromDate(now))
            .where(
              'codeExpiresAt',
              isLessThan: Timestamp.fromDate(soonCutoff),
            )
            .limit(5)
            .get(),
        preApprovedCol
            .where('status', isEqualTo: 'invited')
            .where('invitedAt', isLessThan: Timestamp.fromDate(staleCutoff))
            .limit(5)
            .get(),
      ]).timeout(queryTimeout);

      for (final doc in inviteSnaps[0].docs) {
        final email = (doc.data()['email'] as String?) ?? 'Staff';
        items.add(
          NeedsAttentionItem(
            id: 'exp_${doc.id}',
            title: 'Expiring code: $email',
            subtitle:
                'Staff code will expire soon. Regenerate or share before expiration.',
            type: NeedsAttentionType.expiringCode,
            route: '/admin/onboarding?filter=pending',
          ),
        );
      }

      for (final doc in inviteSnaps[1].docs) {
        final email = (doc.data()['email'] as String?) ?? 'Staff';
        items.add(
          NeedsAttentionItem(
            id: 'stale_${doc.id}',
            title: 'Unclaimed invite: $email',
            subtitle: 'Invited over 7 days ago and has not joined.',
            type: NeedsAttentionType.staleInvite,
            route: '/admin/onboarding?filter=pending',
          ),
        );
      }
    } catch (e) {
      if (!isMissingIndexError(e)) rethrow;
      final invitedSnap = await preApprovedCol
          .where('status', isEqualTo: 'invited')
          .limit(100)
          .get()
          .timeout(queryTimeout);

      int expCount = 0;
      int staleCount = 0;
      for (final doc in invitedSnap.docs) {
        final data = doc.data();
        final email = (data['email'] as String?) ?? 'Staff';
        final rawExp = data['codeExpiresAt'];
        if (expCount < 5 && rawExp is Timestamp) {
          final expDate = rawExp.toDate();
          if (expDate.isAfter(now) && expDate.isBefore(soonCutoff)) {
            expCount++;
            items.add(
              NeedsAttentionItem(
                id: 'exp_${doc.id}',
                title: 'Expiring code: $email',
                subtitle:
                    'Staff code will expire soon. Regenerate or share before expiration.',
                type: NeedsAttentionType.expiringCode,
                route: '/admin/onboarding?filter=pending',
              ),
            );
          }
        }
        final rawInv = data['invitedAt'];
        if (staleCount < 5 && rawInv is Timestamp) {
          if (rawInv.toDate().isBefore(staleCutoff)) {
            staleCount++;
            items.add(
              NeedsAttentionItem(
                id: 'stale_${doc.id}',
                title: 'Unclaimed invite: $email',
                subtitle: 'Invited over 7 days ago and has not joined.',
                type: NeedsAttentionType.staleInvite,
                route: '/admin/onboarding?filter=pending',
              ),
            );
          }
        }
      }
    }

    final deptCountMap = {
      for (final d in deptHeadcounts ?? <DepartmentHeadcountItem>[])
        d.deptId: d.count,
    };

    for (final doc in deptsSnap.docs) {
      final data = doc.data();
      final name = (data['name'] as String?) ?? 'Department';
      final headUid = data['headUid'] as String?;

      if (headUid == null || headUid.trim().isEmpty) {
        items.add(
          NeedsAttentionItem(
            id: 'nohead_${doc.id}',
            title: '$name needs a Department Head',
            subtitle:
                'Assign a lead to enable department broadcasts and oversight.',
            type: NeedsAttentionType.departmentNoHead,
            route: '/admin/notices?sub=departments',
          ),
        );
      }

      final staffCount = deptCountMap[doc.id];
      if (staffCount == 0) {
        items.add(
          NeedsAttentionItem(
            id: 'zerostaff_${doc.id}',
            title: '$name has zero active staff',
            subtitle: 'Assign employees to this department from Onboarding.',
            type: NeedsAttentionType.departmentZeroStaff,
            route: '/admin/onboarding',
          ),
        );
      }
    }

    for (final doc in activeProjectsSnap.docs) {
      final ownerUid = doc.data()['ownerUid'] as String?;
      final projName = (doc.data()['name'] as String?) ?? 'Project';
      if (ownerUid != null && ownerUid.isNotEmpty) {
        final memberDoc =
            await membersCol.doc(ownerUid).get().timeout(queryTimeout);
        if (memberDoc.exists && memberDoc.data()?['status'] == 'revoked') {
          items.add(
            NeedsAttentionItem(
              id: 'revoked_owner_${doc.id}',
              title: '$projName owner access is revoked',
              subtitle: 'Reassign leadership to an active lead or admin.',
              type: NeedsAttentionType.projectRevokedOwner,
              route: '/admin/notices?sub=projects',
            ),
          );
        }
      }
    }

    return items;
  }

  /// 9. Notices Oversight & Policy Acknowledgement Rate (Metadata-only `noticeIndex`)
  /// Strictly avoids reading `Firms/{firmId}/notices` bodies or titles.
  Future<NoticesOversightData> fetchNoticesOversight(
    String firmId, {
    int? activeMembersCount,
  }) async {
    _assertValidFirmId(firmId);
    final noticeIndexCol =
        _db.collection('Firms').doc(firmId).collection('noticeIndex');

    int published = 0;
    int urgent = 0;
    int policy = 0;
    QueryDocumentSnapshot<Map<String, dynamic>>? latestPolicyDoc;

    try {
      final results = await Future.wait([
        noticeIndexCol.where('status', isEqualTo: 'published').count().get(),
        noticeIndexCol
            .where('status', isEqualTo: 'published')
            .where('type', isEqualTo: 'urgent')
            .count()
            .get(),
        noticeIndexCol
            .where('status', isEqualTo: 'published')
            .where('type', isEqualTo: 'policy')
            .count()
            .get(),
        noticeIndexCol
            .where('status', isEqualTo: 'published')
            .where('type', isEqualTo: 'policy')
            .orderBy('createdAt', descending: true)
            .limit(1)
            .get(),
      ]).timeout(queryTimeout);

      published = (results[0] as AggregateQuerySnapshot).count ?? 0;
      urgent = (results[1] as AggregateQuerySnapshot).count ?? 0;
      policy = (results[2] as AggregateQuerySnapshot).count ?? 0;
      final latestSnap = results[3] as QuerySnapshot<Map<String, dynamic>>;
      if (latestSnap.docs.isNotEmpty) {
        latestPolicyDoc = latestSnap.docs.first;
      }
    } catch (e) {
      if (!isMissingIndexError(e)) rethrow;
      debugPrint(
        '[DashboardMetricsRepository] Composite index missing for noticeIndex; using single-field status fallback.',
      );
      final pubSnap = await noticeIndexCol
          .where('status', isEqualTo: 'published')
          .limit(250)
          .get()
          .timeout(queryTimeout);

      published = pubSnap.docs.length;
      DateTime? latestTime;
      for (final doc in pubSnap.docs) {
        final t = doc.data()['type'] as String? ?? 'announcement';
        if (t == 'urgent') urgent++;
        if (t == 'policy') {
          policy++;
          final rawCreated = doc.data()['createdAt'];
          final dt = rawCreated is Timestamp
              ? rawCreated.toDate()
              : DateTime.fromMillisecondsSinceEpoch(0);
          if (latestTime == null || dt.isAfter(latestTime)) {
            latestTime = dt;
            latestPolicyDoc = doc;
          }
        }
      }
    }

    String? latestPolicyId;
    String? latestPolicyAuthor;
    int? latestPolicyVersion;
    int? latestPolicyAudienceCount;
    int latestPolicyAckCount = 0;
    double? latestPolicyAckRate;

    if (latestPolicyDoc != null) {
      final data = latestPolicyDoc.data();
      latestPolicyId = latestPolicyDoc.id;
      latestPolicyAuthor = data['authorName'] as String?;
      latestPolicyVersion = (data['version'] as num?)?.toInt() ?? 1;
      latestPolicyAudienceCount = (data['audienceCount'] as num?)?.toInt();

      final acksSnap = await _db
          .collection('Firms')
          .doc(firmId)
          .collection('notices')
          .doc(latestPolicyId)
          .collection('acks')
          .where('version', isEqualTo: latestPolicyVersion)
          .count()
          .get()
          .timeout(queryTimeout);

      latestPolicyAckCount = acksSnap.count ?? 0;
      final denominator = (latestPolicyAudienceCount != null &&
              latestPolicyAudienceCount > 0)
          ? latestPolicyAudienceCount
          : (activeMembersCount ?? 0);
      latestPolicyAckRate = denominator > 0
          ? ((latestPolicyAckCount / denominator) * 100.0).clamp(0.0, 100.0)
          : 0.0;
    }

    return NoticesOversightData(
      publishedCount: published,
      urgentCount: urgent,
      policyCount: policy,
      latestPolicyNoticeId: latestPolicyId,
      latestPolicyAuthor: latestPolicyAuthor,
      latestPolicyVersion: latestPolicyVersion,
      latestPolicyAckRate: latestPolicyAckRate,
      latestPolicyAckCount: latestPolicyAckCount,
      activeMembersCount: activeMembersCount ?? 0,
      latestPolicyAudienceCount: latestPolicyAudienceCount,
    );
  }

  /// 10. Presence Engagement: Active in last 7 days (Single-field range `count()`)
  Future<PresenceEngagementData> fetchPresenceEngagement(
    String firmId,
    bool showLastSeen,
  ) async {
    _assertValidFirmId(firmId);
    if (!showLastSeen) {
      return const PresenceEngagementData(
        activeInLast7Days: null,
        isPrivacyDisabled: true,
      );
    }

    final presenceCol =
        _db.collection('Firms').doc(firmId).collection('presence');
    final sevenDaysAgo =
        Timestamp.fromDate(DateTime.now().subtract(const Duration(days: 7)));

    final countSnap = await presenceCol
        .where('lastSeenAt', isGreaterThanOrEqualTo: sevenDaysAgo)
        .count()
        .get()
        .timeout(queryTimeout);

    return PresenceEngagementData(
      activeInLast7Days: countSnap.count ?? 0,
      isPrivacyDisabled: false,
    );
  }

  /// 11. Recent Admin Audit Activity (Single-field `createdAt` orderBy)
  Future<List<AuditEntry>> fetchRecentActivity(
    String firmId, {
    int limit = 10,
  }) async {
    _assertValidFirmId(firmId);
    final snapshot = await _db
        .collection('Firms')
        .doc(firmId)
        .collection('auditLog')
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .get()
        .timeout(queryTimeout);

    return snapshot.docs.map((doc) => AuditEntry.fromFirestore(doc)).toList();
  }
}
