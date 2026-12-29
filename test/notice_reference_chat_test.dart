import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pronto_chat/models/chat_message.dart';
import 'package:pronto_chat/models/notice_model.dart';
import 'package:pronto_chat/services/notices_service.dart';
import 'package:pronto_chat/theme/pc_tokens.dart';
import 'package:pronto_chat/widgets/chat/chat_composer_widget.dart';
import 'package:pronto_chat/widgets/chat/message_bubble_widget.dart';
import 'package:pronto_chat/widgets/notices/notice_card.dart';

void main() {
  group('Task 3 - ChatMessage noticeId & Audience Isolation', () {
    test('ChatMessage stores only noticeId without duplicating notice title or body', () {
      final msg = ChatMessage(
        messageId: 'm1',
        senderId: 'u1',
        senderName: 'Ada',
        text: 'Please review this',
        timestamp: DateTime(2026, 12, 29, 10, 0),
        noticeId: 'notice_secret_1',
      );

      final map = msg.toMap();
      expect(map['noticeId'], equals('notice_secret_1'));
      expect(map.containsKey('noticeTitle'), isFalse);
      expect(map.containsKey('noticeBody'), isFalse);
      expect(map.containsKey('noticeSnapshot'), isFalse);

      final parsed = ChatMessage.fromMap(map, 'm1');
      expect(parsed.noticeId, equals('notice_secret_1'));
    });

    test('NoticeModel.isVisibleTo blocks admins & leads outside department audience', () {
      final deptNotice = NoticeModel(
        id: 'n_fin',
        type: NoticeType.announcement,
        title: 'Finance Q4 Audit',
        body: 'Confidential department budget review.',
        audienceKeys: const ['dept:finance'],
        audienceNames: const ['Finance'],
        authorId: 'lead_fin',
        authorName: 'Finance Lead',
        authorLabel: 'Lead',
        createdAt: DateTime(2026, 12, 29),
      );

      // Admin NOT in Finance -> blocked
      expect(
        deptNotice.isVisibleTo(
          uid: 'admin_1',
          departmentId: 'ops',
          isAdminOrLead: true,
        ),
        isFalse,
      );
      // Lead in Engineering -> blocked
      expect(
        deptNotice.isVisibleTo(
          uid: 'lead_eng',
          departmentId: 'eng',
          isAdminOrLead: true,
        ),
        isFalse,
      );
      // Author -> allowed
      expect(
        deptNotice.isVisibleTo(
          uid: 'lead_fin',
          departmentId: 'finance',
        ),
        isTrue,
      );
      // Member in Finance -> allowed
      expect(
        deptNotice.isVisibleTo(
          uid: 'emp_fin',
          departmentId: 'finance',
        ),
        isTrue,
      );
    });
  });

  group('Task 3 - NoticeReferenceCard Rendering (Permitted, Restricted, Edited, Deleted)', () {
    Widget wrapBubble({
      required ChatMessage message,
      required Stream<NoticeReferenceResult> stream,
    }) {
      return MaterialApp(
        theme: PcThemeBuilder.buildLightTheme(),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: MessageBubbleWidget(
              message: message,
              isMine: false,
              isDirectChat: false,
              showReadReceipts: true,
              isConsecutive: false,
              primaryColor: PcTokens.defaultBrandBlue,
              canPin: false,
              onReply: (_) {},
              onPin: (_, _) {},
              onEdit: (_) {},
              onDelete: (_) {},
              onJumpToQuoted: (_) {},
              currentUid: 'viewer_1',
              currentUserName: 'Viewer',
              firmId: 'firm_1',
              noticeFirmId: 'firm_1',
              noticeReferenceStream: stream,
            ),
          ),
        ),
      );
    }

    testWidgets('Permitted viewer sees compact card and live edits', (tester) async {
      final controller = StreamController<NoticeReferenceResult>();
      addTearDown(controller.close);

      final initialNotice = NoticeModel(
        id: 'n1',
        type: NoticeType.announcement,
        title: 'Office Closure Friday',
        body: 'Closed for maintenance.',
        audienceKeys: const ['all'],
        audienceNames: const ['Everyone'],
        authorId: 'u_author',
        authorName: 'HR Team',
        authorLabel: 'Admin',
        createdAt: DateTime(2026, 12, 29),
      );

      final msg = ChatMessage(
        messageId: 'm_ref_1',
        senderId: 'u_sender',
        senderName: 'Sam',
        text: 'See details above',
        timestamp: DateTime(2026, 12, 29, 12, 0),
        noticeId: 'n1',
      );

      await tester.pumpWidget(
        wrapBubble(message: msg, stream: controller.stream),
      );

      controller.add(NoticeReferenceResult.available(initialNotice));
      await tester.pumpAndSettle();

      expect(find.text('Office Closure Friday'), findsOneWidget);
      expect(find.textContaining('HR Team'), findsOneWidget);
      expect(find.textContaining('29 Dec 2026'), findsOneWidget);

      // Live edit arrives
      final editedNotice = NoticeModel(
        id: 'n1',
        type: NoticeType.announcement,
        title: 'Office Closure Friday (Updated)',
        body: 'Closed until 2pm.',
        audienceKeys: const ['all'],
        audienceNames: const ['Everyone'],
        authorId: 'u_author',
        authorName: 'HR Team',
        authorLabel: 'Admin',
        createdAt: DateTime(2026, 12, 29),
        editedAt: DateTime(2026, 12, 29, 13, 0),
      );
      controller.add(NoticeReferenceResult.available(editedNotice));
      await tester.pumpAndSettle();

      expect(find.text('Office Closure Friday (Updated)'), findsOneWidget);
      expect(find.text('• Edited'), findsOneWidget);

      // Notice deleted / retracted -> degrades gracefully
      controller.add(const NoticeReferenceResult.deletedOrRetracted());
      await tester.pumpAndSettle();

      expect(find.text('Notice no longer available'), findsOneWidget);
      expect(find.text('Office Closure Friday (Updated)'), findsNothing);
    });

    testWidgets('Viewer outside audience sees "Notice not available to you" with zero content leaked', (tester) async {
      final msg = ChatMessage(
        messageId: 'm_ref_2',
        senderId: 'u_sender',
        senderName: 'Sam',
        text: '',
        timestamp: DateTime(2026, 12, 29, 12, 0),
        noticeId: 'n_restricted',
      );

      await tester.pumpWidget(
        wrapBubble(
          message: msg,
          stream: Stream.value(
            const NoticeReferenceResult.notAvailableToUser(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Notice not available to you'), findsOneWidget);
      expect(find.textContaining('Finance'), findsNothing);
      expect(find.textContaining('Audit'), findsNothing);
    });
  });

  group('Task 3 - Composer Attachment & NoticeCard Discuss Action', () {
    testWidgets('ChatComposerWidget shows attached notice pill and sends noticeId', (tester) async {
      String? sentNoticeId;
      String? sentText;

      final attached = NoticeModel(
        id: 'n_attach_1',
        type: NoticeType.policy,
        title: 'Security Policy v2',
        body: 'Updated policy.',
        audienceKeys: const ['all'],
        audienceNames: const ['Everyone'],
        authorId: 'u1',
        authorName: 'SecOps',
        authorLabel: 'Admin',
        createdAt: DateTime(2026, 12, 29),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: PcThemeBuilder.buildLightTheme(),
          home: Scaffold(
            body: ChatComposerWidget(
              canPost: true,
              primaryColor: PcTokens.defaultBrandBlue,
              participants: const [],
              canMentionAll: false,
              onCancelReply: () {},
              onCancelEdit: () {},
              onTyping: (_) {},
              currentUid: 'u1',
              firmId: 'firm_1',
              attachedNotice: attached,
              onSendMessage: ({
                required String text,
                List<MessageMention>? mentions,
                MessageReplyTo? replyTo,
                String? editMessageId,
                String? noticeId,
              }) async {
                sentText = text;
                sentNoticeId = noticeId;
              },
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.text('Attached notice'), findsOneWidget);
      expect(find.text('Security Policy v2'), findsOneWidget);

      // Send with empty text (only attached notice) -> enabled and passes noticeId
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(sentText, equals(''));
      expect(sentNoticeId, equals('n_attach_1'));
    });

    testWidgets('NoticeCard renders Discuss in chat button and invokes callback', (tester) async {
      bool discussed = false;
      final notice = NoticeModel(
        id: 'n_card_1',
        type: NoticeType.announcement,
        title: 'All-Hands Sync',
        body: 'Tomorrow at 10am.',
        audienceKeys: const ['all'],
        audienceNames: const ['Everyone'],
        authorId: 'u1',
        authorName: 'Admin',
        authorLabel: 'Admin',
        createdAt: DateTime(2026, 12, 29),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: PcThemeBuilder.buildLightTheme(),
          home: Scaffold(
            body: NoticeCard(
              notice: notice,
              primaryColor: PcTokens.defaultBrandBlue,
              onTap: () {},
              onDiscuss: () => discussed = true,
            ),
          ),
        ),
      );

      expect(find.text('Discuss in chat'), findsOneWidget);
      await tester.tap(find.text('Discuss in chat'));
      await tester.pump();
      expect(discussed, isTrue);
    });
  });
}
