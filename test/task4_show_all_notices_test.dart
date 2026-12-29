import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/models/notice_model.dart';
import 'package:pronto_chat/services/notices_service.dart';
import 'package:pronto_chat/theme/pc_tokens.dart';
import 'package:pronto_chat/widgets/notices/notices_feed_view.dart';

void main() {
  final testFirm = Firm(
    firmId: 'firm_1',
    name: 'Acme Law',
    primaryColor: '#2563EB',
    adminId: 'admin_1',
    createdAt: DateTime(2026, 1, 1),
  );

  NoticeModel makeNotice({
    required String id,
    required String title,
    required DateTime createdAt,
    bool pinned = false,
    NoticeType type = NoticeType.announcement,
    List<String> audienceKeys = const ['all', 'firm'],
    List<String> audienceNames = const ['Everyone'],
  }) {
    return NoticeModel(
      id: id,
      type: type,
      title: title,
      body: 'Body for $title',
      audienceKeys: audienceKeys,
      audienceNames: audienceNames,
      authorId: 'author_1',
      authorName: 'Jordan',
      authorLabel: 'Admin',
      authorDepartment: 'Operations',
      createdAt: createdAt,
      pinned: pinned,
    );
  }

  Widget wrap(Widget child) {
    return MaterialApp(
      theme: PcThemeBuilder.buildLightTheme(
        primaryColor: const Color(0xFF2563EB),
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    );
  }

  group('Task 4: Show All Notices', () {
    test('compareNoticesPinnedFirst orders pinned first, then newest', () {
      final now = DateTime(2026, 6, 15, 12, 0);
      final olderPinned = makeNotice(
        id: 'p_old',
        title: 'Older Pinned',
        createdAt: now.subtract(const Duration(days: 5)),
        pinned: true,
      );
      final newerPinned = makeNotice(
        id: 'p_new',
        title: 'Newer Pinned',
        createdAt: now.subtract(const Duration(hours: 2)),
        pinned: true,
      );
      final newestUnpinned = makeNotice(
        id: 'u_new',
        title: 'Newest Unpinned',
        createdAt: now,
        pinned: false,
      );
      final olderUnpinned = makeNotice(
        id: 'u_old',
        title: 'Older Unpinned',
        createdAt: now.subtract(const Duration(days: 1)),
        pinned: false,
      );

      final list = [olderUnpinned, newerPinned, newestUnpinned, olderPinned]
        ..sort(NoticesService.compareNoticesPinnedFirst);

      expect(
        list.map((n) => n.id).toList(),
        equals(['p_new', 'p_old', 'u_new', 'u_old']),
      );
    });

    test('legacy NoticeModel.fromMap defaults missing pinned, status, createdAt',
        () {
      final model = NoticeModel.fromMap('legacy_1', {
        'title': 'Legacy Notice',
        'body': 'Old doc without pinned/status/createdAt',
        'authorId': 'admin_1',
        'authorName': 'Admin',
        'audienceKeys': ['firm'],
      });

      expect(model.pinned, isFalse);
      expect(model.status, equals('published'));
      expect(
        model.isVisibleTo(uid: 'u1', departmentId: null, isAdminOrLead: false),
        isTrue,
      );
    });

    test('out-of-audience notices stay hidden even for admin/lead', () {
      final deptNotice = makeNotice(
        id: 'dept_only',
        title: 'Tax Dept Confidential',
        createdAt: DateTime(2026, 6, 15, 10, 0),
        audienceKeys: const ['dept:tax', 'user:author_1'],
        audienceNames: const ['Tax'],
      );

      expect(
        deptNotice.isVisibleTo(
          uid: 'admin_other',
          departmentId: 'litigation',
          isAdminOrLead: true,
        ),
        isFalse,
      );
      expect(
        deptNotice.isVisibleTo(
          uid: 'tax_member',
          departmentId: 'tax',
          isAdminOrLead: false,
        ),
        isTrue,
      );
    });

    testWidgets(
        'NoticesFeedView lists both pinned and unpinned published notices even when all are read, ordered pinned first then newest',
        (tester) async {
      final now = DateTime.now();
      final olderPinned = makeNotice(
        id: 'p_old',
        title: 'Pinned Handbook',
        createdAt: now.subtract(const Duration(days: 3)),
        pinned: true,
      );
      final newestUnpinned = makeNotice(
        id: 'u_new',
        title: 'Latest Unpinned Memo',
        createdAt: now.subtract(const Duration(minutes: 10)),
        pinned: false,
      );
      final earlierUnpinned = makeNotice(
        id: 'u_early',
        title: 'Earlier Unpinned Update',
        createdAt: now.subtract(const Duration(days: 2)),
        pinned: false,
      );

      final snap = NoticeFeedSnapshot(
        notices: [earlierUnpinned, newestUnpinned, olderPinned],
        isFromCache: false,
        hasRawMore: false,
        updatedAt: now,
      );

      await tester.pumpWidget(
        wrap(
          NoticesFeedView(
            firm: testFirm,
            uid: 'u1',
            userName: 'Alex',
            userRole: 'employee',
            userStateStream: Stream.value(
              const NoticeUserState(
                readNoticeIds: {'p_old', 'u_new', 'u_early'},
              ),
            ),
            noticesStreamFactory: (_) => Stream.value(snap),
          ),
        ),
      );
      await tester.pump();

      expect(find.text("You're all caught up"), findsOneWidget);
      expect(find.text('Pinned Handbook'), findsOneWidget);
      expect(find.text('Latest Unpinned Memo'), findsOneWidget);
      expect(find.text('Earlier Unpinned Update'), findsOneWidget);

      final pinnedY = tester.getTopLeft(find.text('Pinned Handbook')).dy;
      final newestY = tester.getTopLeft(find.text('Latest Unpinned Memo')).dy;
      final earlierY =
          tester.getTopLeft(find.text('Earlier Unpinned Update')).dy;
      expect(pinnedY, lessThan(newestY));
      expect(newestY, lessThan(earlierY));
    });
  });
}
