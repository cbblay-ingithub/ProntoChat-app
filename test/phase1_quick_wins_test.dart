import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pronto_chat/models/chat_message.dart';
import 'package:pronto_chat/models/chat_polish_models.dart';
import 'package:pronto_chat/models/department.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/models/poll_model.dart';
import 'package:pronto_chat/pages/employee/employee_directory_tab.dart';
import 'package:pronto_chat/pages/employee/employee_profile_tab.dart';
import 'package:pronto_chat/theme/pc_tokens.dart';
import 'package:pronto_chat/widgets/chat/chat_composer_widget.dart';
import 'package:pronto_chat/widgets/chat/image_bubble.dart';
import 'package:pronto_chat/widgets/chat/message_bubble_widget.dart';
import 'package:pronto_chat/widgets/chat/poll_bubble_widget.dart';
import 'package:pronto_chat/widgets/common/pc_avatar.dart';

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
      'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.aggregateQuery',
    ];
    for (final ch in mockedPigeonChannels) {
      messenger.setMockMessageHandler(
        ch,
        (_) => Completer<ByteData?>().future,
      );
    }
  });

  Widget wrap(Widget child, {Color primary = const Color(0xFF00C853)}) {
    return MaterialApp(
      theme: PcThemeBuilder.buildLightTheme(primaryColor: primary),
      home: child,
    );
  }

  group('Phase 1 Profile Quick Wins', () {
    testWidgets(
        'renders About section without AES marketing copy, quiet Sign Out button, and unclipped avatar',
        (tester) async {
      final firm = Firm(
        firmId: 'firm_123',
        name: 'Apex Legal',
        primaryColor: '#00C853',
        adminId: 'admin_1',
        createdAt: DateTime(2026, 1, 1),
      );

      await tester.pumpWidget(
        wrap(
          EmployeeProfileTab(
            uid: 'u1',
            userName: 'Alex Morgan',
            email: 'alex@apexlegal.com',
            firm: firm,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Security & Privacy'), findsNothing);
      expect(find.textContaining('AES-256'), findsNothing);

      expect(find.text('About'), findsOneWidget);
      expect(find.text('Firm ID'), findsOneWidget);
      expect(find.text('firm_123'), findsOneWidget);
      expect(find.text('Role'), findsOneWidget);
      expect(find.text('Department'), findsOneWidget);

      expect(find.text('Sign Out'), findsOneWidget);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(find.byType(TextButton), findsOneWidget);

      final appBarRect = tester.getRect(find.byType(AppBar));
      final avatarRect = tester.getRect(find.byType(PcAvatar));
      expect(avatarRect.top, greaterThanOrEqualTo(appBarRect.bottom));
    });
  });

  group('Phase 1 Chat Quick Wins', () {
    testWidgets('send button is inactive when empty and active when text is entered',
        (tester) async {
      var sendCount = 0;
      await tester.pumpWidget(
        wrap(
          Scaffold(
            body: ChatComposerWidget(
              canPost: true,
              primaryColor: const Color(0xFF2563EB),
              participants: const [],
              canMentionAll: false,
              onCancelReply: () {},
              onCancelEdit: () {},
              onTyping: (_) {},
              onSendMessage: ({
                required String text,
                List<MessageMention>? mentions,
                MessageReplyTo? replyTo,
                String? editMessageId,
              }) async {
                sendCount++;
              },
            ),
          ),
        ),
      );

      final sendBtnFinder = find.widgetWithIcon(IconButton, Icons.send_rounded);
      expect(sendBtnFinder, findsOneWidget);
      expect(tester.widget<IconButton>(sendBtnFinder).onPressed, isNull);

      await tester.enterText(find.byType(TextField), '   ');
      await tester.pump();
      expect(tester.widget<IconButton>(sendBtnFinder).onPressed, isNull);

      await tester.enterText(find.byType(TextField), 'Hello team');
      await tester.pump();
      expect(tester.widget<IconButton>(sendBtnFinder).onPressed, isNotNull);

      await tester.tap(sendBtnFinder);
      await tester.pump();
      expect(sendCount, 1);
    });

    testWidgets(
        'read receipts show single tick for sent, double tick for delivered, and accent-colored double tick for read',
        (tester) async {
      final sentTime = DateTime(2026, 6, 1, 10, 0);
      final msg = ChatMessage(
        messageId: 'm1',
        senderId: 'me',
        senderName: 'Me',
        text: 'Ping',
        timestamp: sentTime,
      );

      Widget buildBubble({ReadPointer? pointer}) {
        return wrap(
          Scaffold(
            body: MessageBubbleWidget(
              message: msg,
              isMine: true,
              isDirectChat: true,
              showReadReceipts: true,
              otherReadPointer: pointer,
              isConsecutive: false,
              primaryColor: const Color(0xFF2563EB),
              canPin: false,
              onReply: (_) {},
              onPin: (_, _) {},
              onEdit: (_) {},
              onDelete: (_) {},
              onJumpToQuoted: (_) {},
            ),
          ),
          primary: const Color(0xFF2563EB),
        );
      }

      // 1. Sent (no pointer yet) -> single tick
      await tester.pumpWidget(buildBubble(pointer: null));
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(find.byIcon(Icons.done_all_rounded), findsNothing);

      // 2. Delivered (pointer older than message) -> double tick on bubble
      await tester.pumpWidget(
        buildBubble(
          pointer: ReadPointer(
            uid: 'other',
            lastReadAt: sentTime.subtract(const Duration(minutes: 1)),
            lastReadMessageId: 'm0',
          ),
        ),
      );
      expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
      final deliveredIcon =
          tester.widget<Icon>(find.byIcon(Icons.done_all_rounded));
      expect(deliveredIcon.color, isNot(const Color(0xFF2563EB)));

      // 3. Read (pointer >= message timestamp) -> accent-colored double tick
      await tester.pumpWidget(
        buildBubble(
          pointer: ReadPointer(
            uid: 'other',
            lastReadAt: sentTime.add(const Duration(seconds: 5)),
            lastReadMessageId: 'm1',
          ),
        ),
      );
      expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
      final readIcon = tester.widget<Icon>(find.byIcon(Icons.done_all_rounded));
      expect(
        readIcon.color,
        PcTokens.readableAccentOnLight(const Color(0xFF2563EB)),
      );
    });

    testWidgets(
        'group messages show avatar only on first message of each sender run',
        (tester) async {
      final firstMsg = ChatMessage(
        messageId: 'g1',
        senderId: 'alice',
        senderName: 'Alice Lee',
        text: 'First message',
        timestamp: DateTime(2026, 6, 1, 9, 0),
      );
      final secondMsg = ChatMessage(
        messageId: 'g2',
        senderId: 'alice',
        senderName: 'Alice Lee',
        text: 'Follow-up message',
        timestamp: DateTime(2026, 6, 1, 9, 1),
      );

      await tester.pumpWidget(
        wrap(
          Scaffold(
            body: Column(
              children: [
                MessageBubbleWidget(
                  message: firstMsg,
                  isMine: false,
                  isDirectChat: false,
                  showReadReceipts: true,
                  isConsecutive: false,
                  primaryColor: const Color(0xFF2563EB),
                  canPin: false,
                  onReply: (_) {},
                  onPin: (_, _) {},
                  onEdit: (_) {},
                  onDelete: (_) {},
                  onJumpToQuoted: (_) {},
                ),
                MessageBubbleWidget(
                  message: secondMsg,
                  isMine: false,
                  isDirectChat: false,
                  showReadReceipts: true,
                  isConsecutive: true,
                  primaryColor: const Color(0xFF2563EB),
                  canPin: false,
                  onReply: (_) {},
                  onPin: (_, _) {},
                  onEdit: (_) {},
                  onDelete: (_) {},
                  onJumpToQuoted: (_) {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.byType(PcAvatar), findsOneWidget);
    });

    testWidgets('closed poll renders muted gray Closed chip instead of red',
        (tester) async {
      final closedPoll = PollModel(
        question: 'Team lunch spot?',
        options: const [
          PollOption(id: 'o1', text: 'Tacos'),
          PollOption(id: 'o2', text: 'Sushi'),
        ],
        optionIds: const ['o1', 'o2'],
        createdBy: 'u2',
        closedAt: DateTime(2026, 5, 1),
      );
      final msg = ChatMessage(
        messageId: 'p1',
        senderId: 'u2',
        senderName: 'Sam',
        text: 'Team lunch spot?',
        timestamp: DateTime(2026, 5, 1),
        type: 'poll',
        poll: closedPoll,
      );

      await tester.pumpWidget(
        wrap(
          Scaffold(
            body: PollBubbleWidget(
              message: msg,
              firmId: 'firm_1',
              conversationId: 'conv_1',
              currentUid: 'u1',
              currentUserRole: 'employee',
              primaryColor: const Color(0xFF2563EB),
              isMine: false,
              participants: const [],
            ),
          ),
        ),
      );
      await tester.pump();

      final closedText = tester.widget<Text>(find.text('Closed'));
      final tokens = PcTokens.light();
      expect(closedText.style?.color, tokens.textMuted);
      expect(closedText.style?.color, isNot(tokens.urgentText));
    });

    testWidgets('image bubble uses dark rounded placeholder container',
        (tester) async {
      final tokens = PcTokens.light();
      final msg = ChatMessage(
        messageId: 'img_1',
        senderId: 'u1',
        senderName: 'Sam',
        text: '',
        timestamp: DateTime(2026, 6, 1),
        type: 'image',
        media: const MediaRef(
          provider: 'cloudinary',
          key: 'sample',
          w: 400,
          h: 300,
          bytes: 12000,
          format: 'webp',
        ),
      );

      await tester.pumpWidget(
        wrap(
          Scaffold(
            body: ImageBubbleWidget(
              message: msg,
              isMine: false,
              primaryColor: const Color(0xFF2563EB),
            ),
          ),
        ),
      );

      final clip = tester.widget<ClipRRect>(find.byType(ClipRRect).first);
      expect(clip.borderRadius, BorderRadius.circular(12));
      final containerFinder = find.descendant(
        of: find.byType(ClipRRect).first,
        matching: find.byType(Container),
      );
      final baseContainer = tester.widget<Container>(containerFinder.first);
      expect(baseContainer.color, tokens.textPrimary);
    });
  });

  group('Phase 1 Directory Quick Wins', () {
    testWidgets(
        'renders department filter chips, small icon button, conditional presence dot, and opens profile sheet on row tap',
        (tester) async {
      final firm = Firm(
        firmId: 'firm_123',
        name: 'Apex Legal',
        primaryColor: '#00C853',
        adminId: 'admin_1',
        createdAt: DateTime(2026, 1, 1),
      );
      final depts = [
        Department(
          deptId: 'd_eng',
          firmId: 'firm_123',
          name: 'Engineering',
          conversationId: 'c_eng',
          createdAt: DateTime(2026, 1, 1),
          createdBy: 'admin_1',
        ),
        Department(
          deptId: 'd_ops',
          firmId: 'firm_123',
          name: 'Operations',
          conversationId: 'c_ops',
          createdAt: DateTime(2026, 1, 1),
          createdBy: 'admin_1',
        ),
      ];
      final members = [
        {
          'uid': 'u2',
          'name': 'Priya Nair',
          'role': 'lead',
          'jobTitle': 'Staff Engineer',
          'departmentId': 'd_eng',
          'email': 'priya@apexlegal.com',
          'lastSeenAt': DateTime.now(),
        },
        {
          'uid': 'u3',
          'name': 'Jordan Vance',
          'role': 'employee',
          'jobTitle': 'Ops Specialist',
          'departmentId': 'd_ops',
          'email': 'jordan@apexlegal.com',
        },
      ];

      await tester.pumpWidget(
        wrap(
          EmployeeDirectoryTab(
            uid: 'u1',
            userName: 'Alex Morgan',
            firm: firm,
            departmentsStream: Stream.value(depts),
            membersStream: Stream.value(members),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Small icon button instead of large ElevatedButton('Message')
      expect(find.byType(ElevatedButton), findsNothing);
      expect(
        find.byIcon(Icons.chat_bubble_outline_rounded),
        findsNWidgets(2),
      );

      // Presence dot shown only for Priya (has lastSeenAt), not Jordan
      expect(
        find.byWidgetPredicate((w) => w is CircleAvatar && w.radius == 4.5),
        findsOneWidget,
      );

      // Filter chips: All, Engineering, Operations
      expect(find.text('All'), findsOneWidget);
      expect(find.text('Engineering'), findsOneWidget);
      expect(find.text('Operations'), findsOneWidget);

      await tester.tap(find.text('Engineering'));
      await tester.pumpAndSettle();
      expect(find.text('Priya Nair'), findsOneWidget);
      expect(find.text('Jordan Vance'), findsNothing);

      // Reset to All and tap row to open profile sheet
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Priya Nair'));
      await tester.pumpAndSettle();

      expect(find.text('priya@apexlegal.com'), findsOneWidget);
      expect(find.text('Role'), findsOneWidget);
      expect(find.text('Department'), findsOneWidget);
      expect(find.text('Email'), findsOneWidget);
      expect(find.text('Team Lead'), findsNWidgets(2));
      expect(find.widgetWithText(ElevatedButton, 'Message'), findsOneWidget);
    });
  });
}
