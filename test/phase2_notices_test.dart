import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/models/media_ref.dart';
import 'package:pronto_chat/models/notice_model.dart';
import 'package:pronto_chat/screens/notices/notice_detail_screen.dart';
import 'package:pronto_chat/services/notices_service.dart';
import 'package:pronto_chat/theme/pc_tokens.dart';
import 'package:pronto_chat/widgets/notices/notice_card.dart';
import 'package:pronto_chat/widgets/notices/notice_reactions_widget.dart';
import 'package:pronto_chat/widgets/notices/notices_feed_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();

  setUpAll(() async {
    await Firebase.initializeApp();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const mockedPigeonChannels = [
      'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.documentReferenceSnapshot',
      'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.querySnapshot',
      'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.documentReferenceGet',
      'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.queryGet',
      'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.documentReferenceSet',
      'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.documentReferenceUpdate',
    ];
    for (final ch in mockedPigeonChannels) {
      messenger.setMockMessageHandler(
        ch,
        (_) => Completer<ByteData?>().future,
      );
    }
  });

  final testFirm = Firm(
    firmId: 'firm_1',
    name: 'Apex Legal',
    primaryColor: '#2563EB',
    adminId: 'admin_1',
    createdAt: DateTime(2026, 1, 1),
  );

  NoticeModel makeNotice({
    required String id,
    String title = 'Notice Title',
    String body = 'Notice body copy',
    NoticeType type = NoticeType.announcement,
    List<String> audienceKeys = const ['all'],
    List<String> audienceNames = const ['Everyone'],
    bool pinned = false,
    bool? requiresAck,
    DateTime? createdAt,
    DateTime? expiresAt,
    String authorDepartment = 'Operations',
    Map<String, String> reactions = const {},
    List<MediaRef> media = const [],
  }) {
    return NoticeModel(
      id: id,
      type: type,
      title: title,
      body: body,
      audienceKeys: audienceKeys,
      audienceNames: audienceNames,
      authorId: 'author_1',
      authorName: 'Taylor Reed',
      authorLabel: 'Admin',
      authorDepartment: authorDepartment,
      pinned: pinned,
      requiresAck: requiresAck,
      createdAt: createdAt ?? DateTime.now(),
      expiresAt: expiresAt,
      reactions: reactions,
      media: media,
    );
  }

  Widget wrap(Widget child) {
    return MaterialApp(
      theme: PcThemeBuilder.buildLightTheme(primaryColor: const Color(0xFF2563EB)),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );
  }

  group('Phase 2 Audience & Grouping Pure Logic', () {
    test('enforces strict audience isolation across all/firm, dept, and user keys', () {
      final allNotice = makeNotice(id: 'n_all', audienceKeys: ['all']);
      final deptEng = makeNotice(
        id: 'n_eng',
        audienceKeys: ['dept:eng'],
        audienceNames: ['Engineering'],
      );
      final userOnly = makeNotice(
        id: 'n_user',
        audienceKeys: ['user:u1'],
        audienceNames: ['Direct Notice'],
      );

      // Employee with no department sees company-wide + direct user only.
      expect(allNotice.isVisibleTo(uid: 'u1', departmentId: null), isTrue);
      expect(userOnly.isVisibleTo(uid: 'u1', departmentId: null), isTrue);
      expect(deptEng.isVisibleTo(uid: 'u1', departmentId: null), isFalse);

      // Employee in Sales does not see Engineering notice.
      expect(deptEng.isVisibleTo(uid: 'u1', departmentId: 'sales'), isFalse);
      // Employee changes to Engineering -> sees Engineering notice.
      expect(deptEng.isVisibleTo(uid: 'u1', departmentId: 'eng'), isTrue);
      // Admin/Lead outside the department audience cannot bypass audienceKeys.
      expect(
        deptEng.isVisibleTo(uid: 'u1', departmentId: 'sales', isAdminOrLead: true),
        isFalse,
      );
    });

    test('groups notices into Pinned & Urgent, Today, Yesterday, This week, Earlier', () {
      final now = DateTime(2026, 6, 15, 14, 0);
      final pinned = makeNotice(
        id: 'pinned',
        pinned: true,
        createdAt: DateTime(2026, 6, 1, 9, 0),
      );
      final urgent = makeNotice(
        id: 'urgent',
        type: NoticeType.urgent,
        createdAt: DateTime(2026, 6, 15, 10, 0),
      );
      final today = makeNotice(
        id: 'today',
        createdAt: DateTime(2026, 6, 15, 9, 0),
      );
      final yesterday = makeNotice(
        id: 'yesterday',
        createdAt: DateTime(2026, 6, 14, 16, 0),
      );
      final thisWeek = makeNotice(
        id: 'week',
        createdAt: DateTime(2026, 6, 11, 12, 0),
      );
      final earlier = makeNotice(
        id: 'earlier',
        createdAt: DateTime(2026, 5, 25, 12, 0),
      );

      final sections = groupNoticesForFeed(
        [pinned, urgent, today, yesterday, thisWeek, earlier],
        now: now,
      );

      expect(
        sections.map((s) => s.title).toList(),
        ['Pinned & Urgent', 'Today', 'Yesterday', 'This week', 'Earlier'],
      );
      expect(sections.first.notices.map((n) => n.id), ['pinned', 'urgent']);
    });

    test('audienceKeysForUser stays <= 30 keys and omits dept key when unassigned', () {
      final noDept = NoticesService.audienceKeysForUser(uid: 'u1');
      expect(noDept, ['all', 'firm', 'user:u1']);
      expect(noDept.length, lessThanOrEqualTo(30));

      final withDept = NoticesService.audienceKeysForUser(
        uid: 'u1',
        departmentId: 'eng',
      );
      expect(withDept, ['all', 'firm', 'dept:eng', 'user:u1']);
    });
  });

  group('Phase 2 NoticesViewState UI States', () {
    testWidgets('loading renders 3 skeleton cards and transitions to error with Retry on timeout',
        (tester) async {
      var attempts = 0;
      final controller = StreamController<NoticeFeedSnapshot>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
        wrap(
          NoticesFeedView(
            firm: testFirm,
            uid: 'u1',
            userName: 'Alex',
            userRole: 'employee',
            loadTimeout: const Duration(milliseconds: 50),
            userStateStream: Stream.value(NoticeUserState.empty),
            noticesStreamFactory: (_) {
              attempts++;
              return controller.stream;
            },
          ),
        ),
      );

      expect(find.byType(NoticeSkeletonCard), findsNWidgets(3));

      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Could not load notices'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(attempts, 2);
      expect(find.byType(NoticeSkeletonCard), findsNWidgets(3));
    });

    testWidgets('emptyNever renders friendly message with no action button',
        (tester) async {
      final snap = NoticeFeedSnapshot(
        notices: const [],
        isFromCache: false,
        hasRawMore: false,
        updatedAt: DateTime(2026, 6, 15, 10, 0),
      );

      await tester.pumpWidget(
        wrap(
          NoticesFeedView(
            firm: testFirm,
            uid: 'u1',
            userName: 'Alex',
            userRole: 'employee',
            userStateStream: Stream.value(NoticeUserState.empty),
            noticesStreamFactory: (_) => Stream.value(snap),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('No notices yet'), findsOneWidget);
      expect(find.byType(OutlinedButton), findsNothing);
    });

    testWidgets(
        'emptyCaughtUp shows You are all caught up and View past notices reveals read notices',
        (tester) async {
      final readNotice = makeNotice(
        id: 'n1',
        title: 'Past Policy Update',
        createdAt: DateTime.now(),
      );
      final snap = NoticeFeedSnapshot(
        notices: [readNotice],
        isFromCache: false,
        hasRawMore: false,
        updatedAt: DateTime.now(),
      );

      await tester.pumpWidget(
        wrap(
          NoticesFeedView(
            firm: testFirm,
            uid: 'u1',
            userName: 'Alex',
            userRole: 'employee',
            userStateStream: Stream.value(
              const NoticeUserState(readNoticeIds: {'n1'}),
            ),
            noticesStreamFactory: (_) => Stream.value(snap),
          ),
        ),
      );
      await tester.pump();

      expect(find.text("You're all caught up"), findsOneWidget);
      expect(find.text('View past notices'), findsOneWidget);
      expect(find.text('Past Policy Update'), findsNothing);

      await tester.tap(find.text('View past notices'));
      await tester.pump();
      expect(find.text('Past Policy Update'), findsOneWidget);
    });

    testWidgets(
        'filters, emptyFiltered Clear filters, offline cache banner, and pagination work',
        (tester) async {
      final requestedLimits = <int>[];
      final unreadNotice = makeNotice(
        id: 'n_info',
        title: 'Office Coffee Upgrade',
        type: NoticeType.announcement,
        audienceKeys: ['all'],
        createdAt: DateTime.now(),
        expiresAt: DateTime.now().add(const Duration(days: 3)),
        media: const [
          MediaRef(
            key: 'coffee',
            w: 400,
            h: 300,
            bytes: 1000,
            format: 'webp',
          ),
        ],
      );
      final deptNotice = makeNotice(
        id: 'n_dept',
        title: 'Eng Release Freeze',
        type: NoticeType.announcement,
        audienceKeys: ['dept:eng'],
        audienceNames: ['Engineering'],
        createdAt: DateTime.now().subtract(const Duration(days: 1)),
      );

      final cachedSnap = NoticeFeedSnapshot(
        notices: [unreadNotice, deptNotice],
        isFromCache: true,
        hasRawMore: true,
        updatedAt: DateTime(2026, 6, 15, 9, 45),
      );

      await tester.pumpWidget(
        wrap(
          NoticesFeedView(
            firm: testFirm,
            uid: 'u1',
            userName: 'Alex',
            userRole: 'employee',
            departmentId: 'eng',
            userStateStream: Stream.value(NoticeUserState.empty),
            noticesStreamFactory: (limit) {
              requestedLimits.add(limit);
              return Stream.value(cachedSnap);
            },
          ),
        ),
      );
      await tester.pump();

      expect(requestedLimits, [10]);
      expect(find.text('Offline - last updated 09:45'), findsOneWidget);
      expect(find.text('Office Coffee Upgrade'), findsOneWidget);
      expect(find.text('Eng Release Freeze'), findsOneWidget);
      expect(find.text('Info'), findsNWidgets(2));
      expect(find.text('Taylor Reed • Operations'), findsNWidgets(2));
      expect(find.textContaining('Expires'), findsOneWidget);

      // Pagination increments 10 -> 20
      final loadMore = find.text('Load more notices');
      await tester.ensureVisible(loadMore);
      await tester.tap(loadMore);
      await tester.pump();
      expect(requestedLimits, [10, 20]);

      // Scroll back to filter chips at the top
      final deptChip = find.text('My department');
      await tester.ensureVisible(deptChip);
      await tester.tap(deptChip);
      await tester.pump();
      expect(find.text('Eng Release Freeze'), findsOneWidget);
      expect(find.text('Office Coffee Upgrade'), findsNothing);

      // Urgent filter -> emptyFiltered with Clear filters
      await tester.tap(find.text('Urgent'));
      await tester.pump();
      expect(find.text('No matching notices'), findsOneWidget);
      expect(find.text('Clear filters'), findsOneWidget);

      await tester.tap(find.text('Clear filters'));
      await tester.pump();
      expect(find.text('Office Coffee Upgrade'), findsOneWidget);
    });
  });

  group('Phase 2 Detail Screen Reactions & Acknowledgement', () {
    testWidgets(
        'detail renders compact map reactions and "I\'ve read this" acknowledgement without comments',
        (tester) async {
      final notice = makeNotice(
        id: 'n_ack',
        title: 'Security Policy 2026',
        body: 'Updated remote access rules.',
        type: NoticeType.policy,
        requiresAck: true,
        reactions: const {'u2': '👍', 'u3': '👍', 'u4': '👀'},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: PcThemeBuilder.buildLightTheme(
            primaryColor: const Color(0xFF2563EB),
          ),
          home: NoticeDetailScreen(
            notice: notice,
            firm: testFirm,
            currentUid: 'u1',
            currentUserName: 'Alex Morgan',
            currentUserRole: 'employee',
          ),
        ),
      );
      await tester.pump();

      expect(find.text("I've read this"), findsOneWidget);
      expect(find.byType(NoticeReactionsWidget), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.textContaining('Comment'), findsNothing);
    });
  });
}
