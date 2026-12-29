import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../models/notice_model.dart';
import '../models/notice_index_model.dart';
import '../models/media_ref.dart';
import 'admin_metrics_invalidator.dart';

/// Snapshot emitted by the single live Notices feed listener.
class NoticeFeedSnapshot {
  final List<NoticeModel> notices;
  final bool isFromCache;
  final bool hasRawMore;
  final DateTime updatedAt;

  const NoticeFeedSnapshot({
    required this.notices,
    required this.isFromCache,
    required this.hasRawMore,
    required this.updatedAt,
  });
}

/// Result emitted by [NoticesService.streamNoticeForReference] for a chat notice card.
enum NoticeReferenceStatus {
  available,
  notAvailableToUser,
  deletedOrRetracted,
}

class NoticeReferenceResult {
  final NoticeReferenceStatus status;
  final NoticeModel? notice;

  const NoticeReferenceResult._({
    required this.status,
    this.notice,
  });

  const NoticeReferenceResult.available(NoticeModel notice)
      : this._(status: NoticeReferenceStatus.available, notice: notice);

  const NoticeReferenceResult.notAvailableToUser()
      : this._(status: NoticeReferenceStatus.notAvailableToUser);

  const NoticeReferenceResult.deletedOrRetracted()
      : this._(status: NoticeReferenceStatus.deletedOrRetracted);
}

/// Consolidated per-user read & acknowledgement state stored in one doc:
/// `Firms/{firmId}/noticeState/{uid}`.
class NoticeUserState {
  final DateTime? lastSeenAt;
  final Set<String> readNoticeIds;
  final Map<String, int> ackedVersions;
  final Set<String> firstWeekDone;
  final bool firstWeekDismissed;

  const NoticeUserState({
    this.lastSeenAt,
    this.readNoticeIds = const {},
    this.ackedVersions = const {},
    this.firstWeekDone = const {},
    this.firstWeekDismissed = false,
  });

  static const NoticeUserState empty = NoticeUserState();

  bool isUnread(NoticeModel notice) {
    if (readNoticeIds.contains(notice.id)) return false;
    if (lastSeenAt != null && !notice.createdAt.isAfter(lastSeenAt!)) {
      return false;
    }
    return true;
  }

  bool isAcknowledged(NoticeModel notice) {
    final ackedVersion = ackedVersions[notice.id];
    if (ackedVersion == null) return false;
    return ackedVersion >= notice.version;
  }

  factory NoticeUserState.fromFirestore(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    if (!doc.exists) return NoticeUserState.empty;
    final data = doc.data() ?? {};

    DateTime? parseDate(dynamic val) {
      if (val is Timestamp) return val.toDate();
      if (val is int) return DateTime.fromMillisecondsSinceEpoch(val);
      if (val is String) return DateTime.tryParse(val);
      return null;
    }

    final rawReadIds = (data['readIds'] as List<dynamic>? ?? [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toSet();

    final Map<String, int> ackMap = {};
    final rawAcked = data['ackedVersions'];
    if (rawAcked is Map) {
      for (final entry in rawAcked.entries) {
        final v = (entry.value as num?)?.toInt();
        if (v != null) {
          ackMap[entry.key.toString()] = v;
        }
      }
    }

    final rawFirstWeekDone = (data['firstWeekDone'] as List<dynamic>? ?? [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toSet();

    return NoticeUserState(
      lastSeenAt: parseDate(data['lastSeenAt']),
      readNoticeIds: rawReadIds,
      ackedVersions: ackMap,
      firstWeekDone: rawFirstWeekDone,
      firstWeekDismissed: data['firstWeekDismissed'] == true,
    );
  }
}

/// Centralized service handling all data operations for the Notices feature.
/// Strictly conforms to Free (Spark) Tier requirements, cache-first patterns,
/// and metadata-only admin oversight.
class NoticesService {
  NoticesService._internal();
  static final NoticesService instance = NoticesService._internal();

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> _noticesCol(String firmId) =>
      _db.collection('Firms').doc(firmId).collection('notices');

  CollectionReference<Map<String, dynamic>> _noticeIndexCol(String firmId) =>
      _db.collection('Firms').doc(firmId).collection('noticeIndex');

  CollectionReference<Map<String, dynamic>> _noticeStateCol(String firmId) =>
      _db.collection('Firms').doc(firmId).collection('noticeState');

  // Throttling timer for noticeState.lastSeenAt updates (at most once every 60s per user)
  DateTime? _lastSeenUpdatedTime;

  // Local cache for notice feed
  List<NoticeModel> _cachedFeed = [];
  DateTime? _lastFeedFetchTime;
  List<NoticeModel> get cachedFeed => List.unmodifiable(_cachedFeed);

  // ── 1. Create Notice (Atomic Batch with NoticeIndex) ────────────────────────
  Future<String> createNotice({
    required String firmId,
    required NoticeType type,
    required String title,
    required String body,
    List<MediaRef> media = const [],
    List<String> videoLinks = const [],
    required List<String> audienceKeys,
    required List<String> audienceNames,
    required String authorId,
    required String authorName,
    required String authorLabel,
    String authorDepartment = '',
    bool pinned = false,
    bool? requiresAck,
    int? audienceCount,
    DateTime? expiresAt,
  }) async {
    final noticeRef = _noticesCol(firmId).doc();
    final indexRef = _noticeIndexCol(firmId).doc(noticeRef.id);
    final now = FieldValue.serverTimestamp();
    final effectiveRequiresAck = requiresAck ?? (type == NoticeType.policy);

    final batch = _db.batch();

    // 1. Notice Document (full content)
    final noticeData = <String, dynamic>{
      'type': type.value,
      'priority': NoticePriorityExtension.fromFields(
        type: type,
        requiresAck: effectiveRequiresAck,
      ).value,
      'title': title.trim(),
      'body': body.trim(),
      'media': media.take(4).map((m) => m.toMap()).toList(),
      'videoLinks': videoLinks.take(3).toList(),
      'audienceKeys': audienceKeys.take(50).toList(),
      'audienceNames': audienceNames.take(50).toList(),
      'authorId': authorId,
      'authorName': authorName,
      'authorLabel': authorLabel,
      if (authorDepartment.isNotEmpty) 'authorDepartment': authorDepartment,
      'pinned': pinned,
      'requiresAck': effectiveRequiresAck,
      'ackCount': 0,
      if (audienceCount != null) 'audienceCount': audienceCount,
      'reactions': <String, String>{},
      if (expiresAt != null) 'expiresAt': Timestamp.fromDate(expiresAt),
      'version': 1,
      'status': 'published',
      'createdAt': now,
    };
    batch.set(noticeRef, noticeData);

    // 2. NoticeIndex Document (metadata-only: NO title, body, media or videoLinks)
    final indexData = <String, dynamic>{
      'authorId': authorId,
      'authorName': authorName,
      'type': type.value,
      'audienceKeys': audienceKeys.take(50).toList(),
      'audienceNames': audienceNames.take(50).toList(),
      'createdAt': now,
      if (expiresAt != null) 'expiresAt': Timestamp.fromDate(expiresAt),
      if (audienceCount != null) 'audienceCount': audienceCount,
      'status': 'published',
      'version': 1,
    };
    batch.set(indexRef, indexData);

    await batch.commit();

    // Invalidate local cache so next refresh gets newest notice
    _lastFeedFetchTime = null;
    _cachedFeed = [];
    AdminMetricsInvalidator.bump();

    return noticeRef.id;
  }

  // ── 2. Edit Notice Content (Author only) ────────────────────────────────────
  Future<void> editNotice({
    required String firmId,
    required NoticeModel existingNotice,
    required String title,
    required String body,
    List<MediaRef> media = const [],
    List<String> videoLinks = const [],
    bool? pinned,
    DateTime? expiresAt,
  }) async {
    final noticeRef = _noticesCol(firmId).doc(existingNotice.id);
    final indexRef = _noticeIndexCol(firmId).doc(existingNotice.id);
    final now = FieldValue.serverTimestamp();

    final newVersion = existingNotice.isPolicy
        ? existingNotice.version + 1
        : existingNotice.version;

    final batch = _db.batch();

    batch.update(noticeRef, {
      'title': title.trim(),
      'body': body.trim(),
      'media': media.take(4).map((m) => m.toMap()).toList(),
      'videoLinks': videoLinks.take(3).toList(),
      if (pinned != null) 'pinned': pinned,
      if (expiresAt != null) 'expiresAt': Timestamp.fromDate(expiresAt),
      'version': newVersion,
      'editedAt': now,
    });

    batch.update(indexRef, {
      'version': newVersion,
      if (expiresAt != null) 'expiresAt': Timestamp.fromDate(expiresAt),
    });

    await batch.commit();
    _lastFeedFetchTime = null;
    AdminMetricsInvalidator.bump();
  }

  // ── 3. Retract Notice (Author or Admin) ──────────────────────────────────────
  Future<void> retractNotice({
    required String firmId,
    required String noticeId,
    required String retractedByUid,
    String? reason,
  }) async {
    final noticeRef = _noticesCol(firmId).doc(noticeId);
    final indexRef = _noticeIndexCol(firmId).doc(noticeId);
    final now = FieldValue.serverTimestamp();

    final batch = _db.batch();

    batch.update(noticeRef, {
      'status': 'retracted',
      'retractedAt': now,
      'retractedBy': retractedByUid,
    });

    batch.update(indexRef, {
      'status': 'retracted',
      'retractedAt': now,
      'retractedBy': retractedByUid,
      if (reason != null && reason.trim().isNotEmpty)
        'retractReason': reason.trim(),
    });

    await batch.commit();
    _lastFeedFetchTime = null;
    AdminMetricsInvalidator.bump();
  }

  /// Builds the Firestore `arrayContainsAny` key set for an employee (<= 30).
  /// Supports both `'all'` and legacy `'firm'` company-wide markers.
  static List<String> audienceKeysForUser({
    required String uid,
    String? departmentId,
  }) {
    final keys = <String>['all', 'firm'];
    if (departmentId != null && departmentId.isNotEmpty) {
      keys.add('dept:$departmentId');
    }
    if (uid.isNotEmpty) {
      keys.add('user:$uid');
    }
    return keys.take(30).toList();
  }

  /// Builds strict legacy-compatible audience keys (`'firm'` and optional `'dept:<id>'`)
  /// used only as a fallback when deployed security rules have not yet been updated
  /// to accept `'all'` / `'user:<uid>'`.
  static List<String> legacyAudienceKeysForUser({String? departmentId}) {
    final keys = <String>['firm'];
    if (departmentId != null && departmentId.isNotEmpty) {
      keys.add('dept:$departmentId');
    }
    return keys;
  }

  /// Sorts notices with pinned items first, then newest by [NoticeModel.createdAt].
  static int compareNoticesPinnedFirst(NoticeModel a, NoticeModel b) {
    if (a.pinned != b.pinned) {
      return a.pinned ? -1 : 1;
    }
    return b.createdAt.compareTo(a.createdAt);
  }

  NoticeFeedSnapshot _buildFeedSnapshotFromLists({
    required Iterable<NoticeModel> candidates,
    required String uid,
    String? departmentId,
    required bool isAdminOrLead,
    required bool isFromCache,
    required bool hasRawMore,
  }) {
    final byId = <String, NoticeModel>{};
    for (final notice in candidates) {
      if (notice.isVisibleTo(
        uid: uid,
        departmentId: departmentId,
        isAdminOrLead: isAdminOrLead,
      )) {
        byId[notice.id] = notice;
      }
    }
    final filtered = byId.values.toList()..sort(compareNoticesPinnedFirst);

    _cachedFeed = filtered;
    _lastFeedFetchTime = DateTime.now();

    return NoticeFeedSnapshot(
      notices: filtered,
      isFromCache: isFromCache,
      hasRawMore: hasRawMore,
      updatedAt: DateTime.now(),
    );
  }

  /// Single live listener for the audience-scoped notices list.
  /// Queries only notices matching the user's [audienceKeys] (`all`, `dept:<id>`,
  /// `user:<uid>`) across all roles so out-of-audience notices never leak, pairs a
  /// pinned-only companion listener so older pinned notices are never dropped,
  /// and falls back to non-indexed / legacy-rule-compatible queries if needed.
  Stream<NoticeFeedSnapshot> streamAudienceNotices({
    required String firmId,
    required String uid,
    String? departmentId,
    int limit = 10,
    bool isAdminOrLead = false,
  }) {
    if (firmId.isEmpty || uid.isEmpty) {
      return Stream.value(
        NoticeFeedSnapshot(
          notices: const [],
          isFromCache: false,
          hasRawMore: false,
          updatedAt: DateTime.now(),
        ),
      );
    }

    late final StreamController<NoticeFeedSnapshot> controller;
    StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? activeSub;
    StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? pinnedSub;
    List<NoticeModel> latestMain = const [];
    List<NoticeModel> latestPinned = const [];
    bool mainHasMore = false;
    bool mainIsFromCache = false;
    bool pinnedIsFromCache = false;
    bool hasMainSnapshot = false;

    void emitMerged() {
      if (controller.isClosed || !hasMainSnapshot) return;
      controller.add(
        _buildFeedSnapshotFromLists(
          candidates: [...latestMain, ...latestPinned],
          uid: uid,
          departmentId: departmentId,
          isAdminOrLead: isAdminOrLead,
          isFromCache: mainIsFromCache || pinnedIsFromCache,
          hasRawMore: mainHasMore,
        ),
      );
    }

    Query<Map<String, dynamic>> buildAudienceQuery(
      List<String> keys, {
      required bool withOrderBy,
      required int rawLimit,
      bool pinnedOnly = false,
    }) {
      Query<Map<String, dynamic>> q = _noticesCol(firmId)
          .where('status', isEqualTo: 'published');
      if (pinnedOnly) {
        q = q.where('pinned', isEqualTo: true);
      }
      q = q.where('audienceKeys', arrayContainsAny: keys);
      if (withOrderBy) {
        q = q.orderBy('createdAt', descending: true);
      }
      return q.limit(rawLimit);
    }

    void attachPinnedCompanion(List<String> keys) {
      if (pinnedSub != null) return;
      pinnedSub = buildAudienceQuery(
        keys,
        withOrderBy: false,
        rawLimit: limit,
        pinnedOnly: true,
      ).snapshots(includeMetadataChanges: false).listen(
        (snapshot) {
          if (controller.isClosed) return;
          latestPinned = snapshot.docs
              .map((d) => NoticeModel.fromFirestore(d))
              .toList();
          pinnedIsFromCache = snapshot.metadata.isFromCache;
          emitMerged();
        },
        onError: (err, _) {
          debugPrint(
            '[NoticesService] Pinned companion query fallback (non-fatal): $err',
          );
        },
      );
    }

    void attachQuery(
      Query<Map<String, dynamic>> query, {
      required int rawLimit,
      required void Function(Object error, StackTrace st) onQueryError,
      List<String>? pinnedCompanionKeys,
    }) {
      activeSub?.cancel();
      activeSub = query.snapshots(includeMetadataChanges: true).listen(
        (snapshot) {
          if (controller.isClosed) return;
          hasMainSnapshot = true;
          latestMain = snapshot.docs
              .map((d) => NoticeModel.fromFirestore(d))
              .toList();
          mainHasMore = snapshot.docs.length >= rawLimit;
          mainIsFromCache = snapshot.metadata.isFromCache;
          emitMerged();
          if (pinnedCompanionKeys != null && pinnedSub == null) {
            attachPinnedCompanion(pinnedCompanionKeys);
          }
        },
        onError: onQueryError,
      );
    }

    controller = StreamController<NoticeFeedSnapshot>(
      onListen: () {
        final primaryKeys = audienceKeysForUser(
          uid: uid,
          departmentId: departmentId,
        );
        final legacyKeys = legacyAudienceKeysForUser(
          departmentId: departmentId,
        );

        void attachLegacyFirmOnlyFallback() {
          attachQuery(
            buildAudienceQuery(
              const ['firm'],
              withOrderBy: false,
              rawLimit: limit * 3,
            ),
            rawLimit: limit * 3,
            onQueryError: (err, st) {
              if (!controller.isClosed) {
                controller.addError(err, st);
              }
            },
          );
        }

        void attachLegacyFallback() {
          attachQuery(
            buildAudienceQuery(
              legacyKeys,
              withOrderBy: false,
              rawLimit: limit * 3,
            ),
            rawLimit: limit * 3,
            onQueryError: (err, st) {
              final lower = err.toString().toLowerCase();
              if (legacyKeys.length > 1 &&
                  (lower.contains('permission-denied') ||
                      lower.contains('permission_denied'))) {
                debugPrint(
                  '[NoticesService] Legacy dept query permission-denied, falling back to firm-wide notices: $err',
                );
                attachLegacyFirmOnlyFallback();
              } else if (!controller.isClosed) {
                controller.addError(err, st);
              }
            },
          );
        }

        void attachNoOrderFallback() {
          attachQuery(
            buildAudienceQuery(
              primaryKeys,
              withOrderBy: false,
              rawLimit: limit * 3,
            ),
            rawLimit: limit * 3,
            onQueryError: (err, st) {
              final lower = err.toString().toLowerCase();
              if (lower.contains('permission-denied') ||
                  lower.contains('permission_denied')) {
                debugPrint(
                  '[NoticesService] Falling back to legacy audienceKeys due to permission-denied: $err',
                );
                attachLegacyFallback();
              } else if (!controller.isClosed) {
                controller.addError(err, st);
              }
            },
          );
        }

        attachQuery(
          buildAudienceQuery(
            primaryKeys,
            withOrderBy: true,
            rawLimit: limit,
          ),
          rawLimit: limit,
          pinnedCompanionKeys: primaryKeys,
          onQueryError: (err, st) {
            final lower = err.toString().toLowerCase();
            if (lower.contains('failed-precondition') ||
                lower.contains('requires an index')) {
              debugPrint(
                '[NoticesService] Primary notice stream index unavailable, using client-sort fallback: $err',
              );
              attachNoOrderFallback();
            } else if (lower.contains('permission-denied') ||
                lower.contains('permission_denied')) {
              debugPrint(
                '[NoticesService] Primary notice stream permission-denied, trying legacy audienceKeys: $err',
              );
              attachLegacyFallback();
            } else if (!controller.isClosed) {
              controller.addError(err, st);
            }
          },
        );
      },
      onCancel: () async {
        await activeSub?.cancel();
        await pinnedSub?.cancel();
        activeSub = null;
        pinnedSub = null;
      },
    );

    return controller.stream;
  }

  /// Safely loads a single notice for direct/deep-link opening.
  /// Returns `null` without leaking metadata if missing, outside audience,
  /// retracted, expired, or blocked by security rules.
  Future<NoticeModel?> fetchNoticeForViewer({
    required String firmId,
    required String noticeId,
    required String uid,
    String? departmentId,
    bool isAdminOrLead = false,
  }) async {
    if (firmId.isEmpty || noticeId.isEmpty) return null;
    try {
      final doc = await _noticesCol(firmId).doc(noticeId).get();
      if (!doc.exists) return null;
      final notice = NoticeModel.fromFirestore(doc);
      if (!notice.isVisibleTo(
        uid: uid,
        departmentId: departmentId,
        isAdminOrLead: isAdminOrLead,
      )) {
        return null;
      }
      return notice;
    } catch (_) {
      return null;
    }
  }

  /// Live single-doc listener for chat notice reference cards.
  /// Reflects edits in real time, and safely maps retracted, deleted,
  /// out-of-audience, and `permission-denied` responses to non-leaking states.
  Stream<NoticeReferenceResult> streamNoticeForReference({
    required String firmId,
    required String noticeId,
    required String uid,
    String? departmentId,
  }) {
    if (firmId.trim().isEmpty || noticeId.trim().isEmpty) {
      return Stream.value(const NoticeReferenceResult.deletedOrRetracted());
    }

    return _noticesCol(firmId)
        .doc(noticeId)
        .snapshots()
        .map((doc) {
          if (!doc.exists) {
            return const NoticeReferenceResult.deletedOrRetracted();
          }
          final notice = NoticeModel.fromFirestore(doc);
          if (notice.isRetracted) {
            return const NoticeReferenceResult.deletedOrRetracted();
          }
          if (!notice.isVisibleTo(uid: uid, departmentId: departmentId)) {
            return const NoticeReferenceResult.notAvailableToUser();
          }
          return NoticeReferenceResult.available(notice);
        })
        .handleError((Object err, StackTrace _) {
          // Return non-leaking unauthorized state on permission-denied / index errors
        })
        .transform(
          StreamTransformer<NoticeReferenceResult, NoticeReferenceResult>.fromHandlers(
            handleData: (data, sink) => sink.add(data),
            handleError: (error, _, sink) {
              sink.add(const NoticeReferenceResult.notAvailableToUser());
            },
          ),
        );
  }

  // ── 4. Feed Queries (Cache-first with pull-to-refresh & pagination) ──────────
  Future<List<NoticeModel>> fetchFeedNotices({
    required String firmId,
    String? userDepartmentId,
    String uid = '',
    int limit = 10,
    DocumentSnapshot? startAfterDoc,
    bool forceRefresh = false,
  }) async {
    // Return cached in-memory feed if fresh (< 5 minutes) and not force refreshing or paginating
    if (!forceRefresh && startAfterDoc == null && _cachedFeed.isNotEmpty && _lastFeedFetchTime != null) {
      final elapsed = DateTime.now().difference(_lastFeedFetchTime!);
      if (elapsed < const Duration(minutes: 5)) {
        return _cachedFeed;
      }
    }

    final audienceFilter = audienceKeysForUser(
      uid: uid,
      departmentId: userDepartmentId,
    );

    Query<Map<String, dynamic>> query = _noticesCol(firmId)
        .where('status', isEqualTo: 'published')
        .where('audienceKeys', arrayContainsAny: audienceFilter)
        .orderBy('createdAt', descending: true)
        .limit(limit);

    if (startAfterDoc != null) {
      query = query.startAfterDocument(startAfterDoc);
    }

    QuerySnapshot<Map<String, dynamic>> snapshot;
    try {
      snapshot = await query.get(const GetOptions(source: Source.serverAndCache));
    } catch (e) {
      debugPrint('[NoticesService] Primary query with orderBy failed ($e). Falling back to non-indexed query with client-side sort.');
      try {
        final fallbackQuery = _noticesCol(firmId)
            .where('status', isEqualTo: 'published')
            .where('audienceKeys', arrayContainsAny: audienceFilter)
            .limit(limit * 3);
        snapshot = await fallbackQuery.get();
      } catch (e2) {
        debugPrint('[NoticesService] Fallback query failed: $e2');
        rethrow;
      }
    }

    final notices = snapshot.docs
        .map((d) => NoticeModel.fromFirestore(d))
        .where((n) => !n.isExpired)
        .toList();

    // Ensure strictly sorted newest-first
    notices.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final result = notices.take(limit).toList();

    if (startAfterDoc == null) {
      _cachedFeed = result;
      _lastFeedFetchTime = DateTime.now();
    }

    return result;
  }

  /// Get up to 3 pinned unexpired notices addressed to the user
  Future<List<NoticeModel>> fetchPinnedNotices({
    required String firmId,
    String? userDepartmentId,
    String uid = '',
  }) async {
    final audienceFilter = audienceKeysForUser(
      uid: uid,
      departmentId: userDepartmentId,
    );

    try {
      QuerySnapshot<Map<String, dynamic>> snapshot;
      try {
        snapshot = await _noticesCol(firmId)
            .where('status', isEqualTo: 'published')
            .where('pinned', isEqualTo: true)
            .where('audienceKeys', arrayContainsAny: audienceFilter)
            .orderBy('createdAt', descending: true)
            .limit(3)
            .get(const GetOptions(source: Source.serverAndCache));
      } catch (e) {
        debugPrint('[NoticesService] fetchPinnedNotices primary failed ($e), falling back to client sort');
        snapshot = await _noticesCol(firmId)
            .where('status', isEqualTo: 'published')
            .where('pinned', isEqualTo: true)
            .where('audienceKeys', arrayContainsAny: audienceFilter)
            .limit(10)
            .get();
      }

      final notices = snapshot.docs
          .map((d) => NoticeModel.fromFirestore(d))
          .where((n) => !n.isExpired)
          .toList();
      notices.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return notices.take(3).toList();
    } catch (e) {
      debugPrint('[NoticesService] Error fetching pinned notices: $e');
      return [];
    }
  }

  // ── 5. Urgent Foreground Notifier Stream (Limit 1) ──────────────────────────
  Stream<NoticeModel?> streamLatestUrgentNotice({
    required String firmId,
    String? userDepartmentId,
    String uid = '',
  }) {
    final audienceFilter = audienceKeysForUser(
      uid: uid,
      departmentId: userDepartmentId,
    );

    return _noticesCol(firmId)
        .where('status', isEqualTo: 'published')
        .where('type', isEqualTo: 'urgent')
        .where('audienceKeys', arrayContainsAny: audienceFilter)
        .orderBy('createdAt', descending: true)
        .limit(1)
        .snapshots()
        .map((snapshot) {
      if (snapshot.docs.isEmpty) return null;
      final notice = NoticeModel.fromFirestore(snapshot.docs.first);
      return notice.isExpired ? null : notice;
    });
  }

  // ── 6. Reach Preview (Debounced count() aggregate query) ─────────────────────
  Future<int> computeReach({
    required String firmId,
    required List<String> audienceKeys,
  }) async {
    try {
      if (audienceKeys.contains('all') || audienceKeys.contains('firm')) {
        final agg = await _db
            .collection('Firms')
            .doc(firmId)
            .collection('members')
            .where('status', isEqualTo: 'active')
            .count()
            .get();
        return agg.count ?? 0;
      }

      int total = 0;
      for (final key in audienceKeys) {
        if (key.startsWith('dept:')) {
          final deptId = key.substring(5);
          final agg = await _db
              .collection('Firms')
              .doc(firmId)
              .collection('members')
              .where('departmentId', isEqualTo: deptId)
              .where('status', isEqualTo: 'active')
              .count()
              .get();
          total += agg.count ?? 0;
        } else if (key.startsWith('user:')) {
          total += 1;
        }
      }
      return total;
    } catch (e) {
      debugPrint('[NoticesService] Error computing reach: $e');
      return 0;
    }
  }

  // ── 7. Reactions Subcollection & Aggregates ─────────────────────────────────
  static const List<String> allowedEmojis = ['👍', '✅', '❤️', '🎉', '👀'];

  Future<Map<String, int>> getReactionCounts(String firmId, String noticeId) async {
    final reactionsCol = _noticesCol(firmId).doc(noticeId).collection('reactions');
    final Map<String, int> counts = {};

    for (final emoji in allowedEmojis) {
      try {
        final agg = await reactionsCol.where('emoji', isEqualTo: emoji).count().get();
        counts[emoji] = agg.count ?? 0;
      } catch (e) {
        counts[emoji] = 0;
      }
    }
    return counts;
  }

  Stream<NoticeReaction?> streamUserReaction(String firmId, String noticeId, String uid) {
    return _noticesCol(firmId)
        .doc(noticeId)
        .collection('reactions')
        .doc(uid)
        .snapshots()
        .map((doc) => doc.exists ? NoticeReaction.fromFirestore(doc) : null);
  }

  Future<void> toggleReaction({
    required String firmId,
    required String noticeId,
    required String uid,
    required String emoji,
    String? currentEmoji,
  }) async {
    final noticeDocRef = _noticesCol(firmId).doc(noticeId);
    final isRemoving = currentEmoji == emoji;

    // Preferred path: compact map `reactions.<uid>` on the notice document.
    try {
      await noticeDocRef.update({
        'reactions.$uid': isRemoving ? FieldValue.delete() : emoji,
      });
      return;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
    }

    // Legacy fallback before updated Firestore rules are deployed.
    final docRef = noticeDocRef.collection('reactions').doc(uid);
    if (isRemoving) {
      await docRef.delete();
    } else {
      await docRef.set({
        'emoji': emoji,
        'at': FieldValue.serverTimestamp(),
      });
    }
  }

  // ── 8. Policy / Notice Acknowledgements ─────────────────────────────────────
  Future<void> acknowledgeNotice({
    required String firmId,
    required NoticeModel notice,
    required String uid,
    required String userName,
  }) async {
    // 1. Always record in single per-user noticeState document (1 write, 0 reads).
    await _noticeStateCol(firmId).doc(uid).set({
      'ackedVersions.${notice.id}': notice.version,
      'readIds': FieldValue.arrayUnion([notice.id]),
    }, SetOptions(merge: true));

    // 2. Increment compact ackCount on notice doc (best-effort if pre-rules).
    try {
      await _noticesCol(firmId).doc(notice.id).update({
        'ackCount': FieldValue.increment(1),
      });
    } catch (_) {}

    // 3. Preserve legacy policy ack subcollection record when applicable.
    if (notice.isPolicy) {
      try {
        await _noticesCol(firmId)
            .doc(notice.id)
            .collection('acks')
            .doc(uid)
            .set({
          'version': notice.version,
          'userName': userName,
          'at': FieldValue.serverTimestamp(),
        });
      } catch (_) {}
    }
  }

  Future<int> getAckCount(String firmId, String noticeId, int version) async {
    try {
      final agg = await _noticesCol(firmId)
          .doc(noticeId)
          .collection('acks')
          .where('version', isEqualTo: version)
          .count()
          .get();
      return agg.count ?? 0;
    } catch (e) {
      return 0;
    }
  }

  Stream<NoticeAck?> streamUserAck(String firmId, String noticeId, String uid) {
    return _noticesCol(firmId)
        .doc(noticeId)
        .collection('acks')
        .doc(uid)
        .snapshots()
        .map((doc) => doc.exists ? NoticeAck.fromFirestore(doc) : null);
  }

  Future<void> acknowledgePolicy({
    required String firmId,
    required String noticeId,
    required String uid,
    required int version,
    required String userName,
  }) async {
    await _noticesCol(firmId).doc(noticeId).collection('acks').doc(uid).set({
      'version': version,
      'userName': userName,
      'at': FieldValue.serverTimestamp(),
    });
  }

  Future<List<NoticeAck>> getAcknowledgedUsers({
    required String firmId,
    required String noticeId,
    required int version,
    int limit = 50,
  }) async {
    try {
      final snapshot = await _noticesCol(firmId)
          .doc(noticeId)
          .collection('acks')
          .where('version', isEqualTo: version)
          .orderBy('at', descending: true)
          .limit(limit)
          .get();

      return snapshot.docs.map((d) => NoticeAck.fromFirestore(d)).toList();
    } catch (e) {
      debugPrint('[NoticesService] Error fetching acknowledgements: $e');
      return [];
    }
  }

  // ── 9. Views Tracking (First open only) ──────────────────────────────────────
  Future<void> recordView({
    required String firmId,
    required String noticeId,
    required String uid,
  }) async {
    final viewRef = _noticesCol(firmId).doc(noticeId).collection('views').doc(uid);
    try {
      // Write view document once on first detail open
      await viewRef.set({
        'at': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // Ignored if already recorded or permission check fails
    }
  }

  Future<int> getViewCount(String firmId, String noticeId) async {
    try {
      final agg = await _noticesCol(firmId).doc(noticeId).collection('views').count().get();
      return agg.count ?? 0;
    } catch (e) {
      return 0;
    }
  }

  // ── 10. NoticeState (Read & Ack State in Single Per-User Doc) ──────────────
  Stream<NoticeUserState> streamNoticeUserState(String firmId, String uid) {
    return _noticeStateCol(firmId)
        .doc(uid)
        .snapshots()
        .map(NoticeUserState.fromFirestore);
  }

  Future<void> markNoticeRead(
    String firmId,
    String uid,
    String noticeId,
  ) async {
    try {
      await _noticeStateCol(firmId).doc(uid).set({
        'readIds': FieldValue.arrayUnion([noticeId]),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[NoticesService] Error marking notice read: $e');
    }
  }

  Stream<DateTime?> streamLastSeenAt(String firmId, String uid) {
    return _noticeStateCol(firmId).doc(uid).snapshots().map((doc) {
      if (!doc.exists) return null;
      final data = doc.data() ?? {};
      final val = data['lastSeenAt'];
      if (val is Timestamp) return val.toDate();
      if (val is int) return DateTime.fromMillisecondsSinceEpoch(val);
      if (val is String) return DateTime.tryParse(val);
      return null;
    });
  }

  Future<void> updateLastSeenAt(String firmId, String uid) async {
    final now = DateTime.now();
    if (_lastSeenUpdatedTime != null && now.difference(_lastSeenUpdatedTime!).inSeconds < 60) {
      return; // Throttled to at most once per 60s
    }
    _lastSeenUpdatedTime = now;

    try {
      await _noticeStateCol(firmId).doc(uid).set({
        'lastSeenAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[NoticesService] Error updating noticeState: $e');
    }
  }

  /// Marks a First Week onboarding checklist step complete on `noticeState/{uid}`.
  /// Rides on the already-open single-doc listener (0 extra reads).
  Future<void> markFirstWeekStepDone({
    required String firmId,
    required String uid,
    required String stepKey,
  }) async {
    if (stepKey.isEmpty) return;
    try {
      await _noticeStateCol(firmId).doc(uid).set({
        'firstWeekDone': FieldValue.arrayUnion([stepKey]),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[NoticesService] Error marking first-week step: $e');
    }
  }

  /// Dismisses the First Week onboarding checklist on `noticeState/{uid}`.
  Future<void> dismissFirstWeekChecklist({
    required String firmId,
    required String uid,
  }) async {
    try {
      await _noticeStateCol(firmId).doc(uid).set({
        'firstWeekDismissed': true,
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[NoticesService] Error dismissing first-week checklist: $e');
    }
  }

  // ── 11. Admin NoticeIndex Oversight ─────────────────────────────────────────
  Future<List<NoticeIndexModel>> fetchNoticeIndexList({
    required String firmId,
    String? statusFilter,
    NoticeType? typeFilter,
    String? authorIdFilter,
    DocumentSnapshot? startAfterDoc,
    int limit = 20,
  }) async {
    Query<Map<String, dynamic>> query = _noticeIndexCol(firmId)
        .orderBy('createdAt', descending: true);

    if (statusFilter != null && statusFilter != 'all') {
      query = query.where('status', isEqualTo: statusFilter);
    }
    if (typeFilter != null) {
      query = query.where('type', isEqualTo: typeFilter.value);
    }
    if (authorIdFilter != null && authorIdFilter.isNotEmpty) {
      query = query.where('authorId', isEqualTo: authorIdFilter);
    }

    if (startAfterDoc != null) {
      query = query.startAfterDocument(startAfterDoc);
    }

    final snapshot = await query.limit(limit).get();
    return snapshot.docs.map((d) => NoticeIndexModel.fromFirestore(d)).toList();
  }

  // ── 12. Publisher Management (Admin toggle) ─────────────────────────────────
  Future<void> setNoticePublisher({
    required String firmId,
    required String memberUid,
    required bool isPublisher,
  }) async {
    await _db
        .collection('Firms')
        .doc(firmId)
        .collection('members')
        .doc(memberUid)
        .update({
      'noticePublisher': isPublisher,
    });
  }

  // ── 13. Notice Settings (leadsMayTargetBeyondOwnDepartment) ───────────────────
  Future<void> updateLeadsMayTargetSetting({
    required String firmId,
    required bool allowed,
  }) async {
    await _db.collection('Firms').doc(firmId).update({
      'notices.leadsMayTargetBeyondOwnDepartment': allowed,
    });
  }

  /// Idempotently patches legacy notice documents readable by the caller
  /// that are missing `pinned`, `status`, `createdAt`, or `'all'` alongside `'firm'`
  /// in `audienceKeys` so they remain queryable by all feed queries.
  Future<int> backfillLegacyNotices(
    String firmId, {
    bool dryRun = false,
  }) async {
    if (firmId.isEmpty) return 0;
    final snap = await _noticesCol(firmId).get();
    var updatedCount = 0;
    for (final doc in snap.docs) {
      final data = doc.data();
      final updates = <String, dynamic>{};
      if (!data.containsKey('pinned') || data['pinned'] == null) {
        updates['pinned'] = false;
      }
      if (!data.containsKey('status') ||
          (data['status'] is String && (data['status'] as String).isEmpty)) {
        updates['status'] = 'published';
      }
      if (!data.containsKey('createdAt') || data['createdAt'] == null) {
        updates['createdAt'] =
            data['updatedAt'] ?? FieldValue.serverTimestamp();
      }
      final rawKeys =
          (data['audienceKeys'] as List?)?.map((e) => e.toString()).toList() ??
              <String>[];
      if (rawKeys.contains('firm') && !rawKeys.contains('all')) {
        updates['audienceKeys'] = [...rawKeys, 'all'];
      } else if (rawKeys.isEmpty && data['audienceType'] == 'firm') {
        updates['audienceKeys'] = ['all', 'firm'];
      }
      if (updates.isNotEmpty) {
        updatedCount++;
        if (!dryRun) {
          await doc.reference.update(updates);
        }
      }
    }
    return updatedCount;
  }
}
