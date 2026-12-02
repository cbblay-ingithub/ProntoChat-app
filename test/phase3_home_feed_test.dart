import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pronto_chat/models/active_chat_selection.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/models/membership.dart';
import 'package:pronto_chat/models/mention_inbox_item.dart';
import 'package:pronto_chat/models/notice_model.dart';
import 'package:pronto_chat/models/poll_model.dart';
import 'package:pronto_chat/pages/employee/employee_home_tab.dart';
import 'package:pronto_chat/services/notices_service.dart';
import 'package:pronto_chat/theme/pc_tokens.dart';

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
      'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.documentReferenceUpdate',
    ];
    for (final ch in mockedPigeonChannels) {
      messenger.setMockMessageHandler(
        ch,
        (_) => Completer<ByteData?>().future,
      );
    }
  });

  testWidgets(
      'Home renders compact greeting, pinned/urgent notices, mentions, polls awaiting vote, and latest notices in order',
      (tester) async {
    final firm = Firm(
      firmId: 'firm_1',
      name: 'Apex Legal',
      primaryColor: '#2563EB',
      adminId: 'admin_1',
      createdAt: DateTime(2026, 1, 1),
    );

    final pinnedNotice = NoticeModel(
      id: 'n_pin',
      type: NoticeType.urgent,
      title: 'Server Maintenance Tonight',
      body: 'Scheduled window at 23:00.',
      audienceKeys: const ['all'],
      audienceNames: const ['Everyone'],
      authorId: 'admin_1',
      authorName: 'Jordan',
      authorLabel: 'Admin',
      pinned: true,
      createdAt: DateTime.now(),
    );

    final latestNotice = NoticeModel(
      id: 'n_latest',
      type: NoticeType.announcement,
      title: 'Q3 Roadmap Kickoff',
      body: 'Join the planning review.',
      audienceKeys: const ['all'],
      audienceNames: const ['Everyone'],
      authorId: 'admin_1',
      authorName: 'Jordan',
      authorLabel: 'Admin',
      createdAt: DateTime.now(),
    );

    final mention = MentionInboxItem(
      messageId: 'm_1',
      conversationId: 'all_staff',
      senderId: 'u2',
      senderName: 'Priya Nair',
      snippet: '@Alex please review the draft',
      createdAt: DateTime.now(),
      read: false,
    );

    final awaitingPoll = AwaitingPollItem(
      firmId: 'firm_1',
      conversationId: 'general',
      channelTitle: 'Team Chat',
      channelKind: 'general',
      messageId: 'poll_1',
      senderName: 'Sam',
      timestamp: DateTime.now(),
      poll: PollModel(
        question: 'Friday standup time?',
        options: const [
          PollOption(id: 'o1', text: '9:30 AM'),
          PollOption(id: 'o2', text: '10:00 AM'),
        ],
        optionIds: const ['o1', 'o2'],
        createdBy: 'u3',
      ),
    );

    ActiveChatSelection? openedChat;

    await tester.pumpWidget(
      MaterialApp(
        theme: PcThemeBuilder.buildLightTheme(
          primaryColor: const Color(0xFF2563EB),
        ),
        home: EmployeeHomeTab(
          uid: 'u1',
          userName: 'Alex Morgan',
          firm: firm,
          onNavigateToTab: (_) {},
          onOpenChat: (sel) => openedChat = sel,
          memberStream: Stream.value(
            Membership(
              membershipId: 'u1',
              uid: 'u1',
              firmId: 'firm_1',
              role: MembershipRole.employee,
              status: MembershipStatus.active,
              departmentId: 'eng',
              joinedAt: DateTime(2026, 1, 1),
            ),
          ),
          mentionsStream: Stream.value([mention]),
          awaitingPollsLoader: () async => [awaitingPoll],
          noticeUserStateStream: Stream.value(NoticeUserState.empty),
          noticesStreamFactory: (_) => Stream.value(
            NoticeFeedSnapshot(
              notices: [pinnedNotice, latestNotice],
              isFromCache: false,
              hasRawMore: false,
              updatedAt: DateTime.now(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Shortcut tiles must be gone
    expect(find.text('#all-staff'), findsNothing);
    expect(find.text('Direct Chats'), findsNothing);
    expect(find.textContaining('birthday', findRichText: true), findsNothing);
    expect(find.textContaining('anniversary', findRichText: true), findsNothing);

    // All 5 sections present
    final greetingFinder = find.textContaining(', Alex');
    final pinnedHeaderFinder = find.text('Pinned & Urgent');
    final mentionsHeaderFinder = find.text('Mentions');
    final pollsHeaderFinder = find.text('Polls awaiting your vote');
    final latestHeaderFinder = find.text('Latest notices');

    expect(greetingFinder, findsOneWidget);
    expect(pinnedHeaderFinder, findsOneWidget);
    expect(mentionsHeaderFinder, findsOneWidget);
    expect(pollsHeaderFinder, findsOneWidget);
    expect(latestHeaderFinder, findsOneWidget);

    // Verify top-to-bottom section order
    expect(
      tester.getTopLeft(greetingFinder).dy,
      lessThan(tester.getTopLeft(pinnedHeaderFinder).dy),
    );
    expect(
      tester.getTopLeft(pinnedHeaderFinder).dy,
      lessThan(tester.getTopLeft(mentionsHeaderFinder).dy),
    );
    expect(
      tester.getTopLeft(mentionsHeaderFinder).dy,
      lessThan(tester.getTopLeft(pollsHeaderFinder).dy),
    );
    expect(
      tester.getTopLeft(pollsHeaderFinder).dy,
      lessThan(tester.getTopLeft(latestHeaderFinder).dy),
    );

    // Pinned notice appears in top Pinned & Urgent section and not duplicated below
    expect(find.text('Server Maintenance Tonight'), findsOneWidget);
    expect(find.text('Q3 Roadmap Kickoff'), findsOneWidget);

    // Mention item & poll awaiting vote render
    expect(find.text('Priya Nair mentioned you'), findsOneWidget);
    expect(find.text('Friday standup time?'), findsOneWidget);
    expect(find.text('9:30 AM'), findsOneWidget);

    // Tapping mention opens channel callback
    await tester.tap(find.text('Priya Nair mentioned you'));
    await tester.pump();
    expect(openedChat?.conversationId, 'all_staff');
  });
}
