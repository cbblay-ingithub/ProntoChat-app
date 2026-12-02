import 'dart:async';
import 'dart:math' as math;
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pronto_chat/models/active_chat_selection.dart';
import 'package:pronto_chat/models/chat_message.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/models/membership.dart';
import 'package:pronto_chat/models/notice_model.dart';
import 'package:pronto_chat/pages/employee/employee_home_tab.dart';
import 'package:pronto_chat/pages/employee/employee_profile_tab.dart';
import 'package:pronto_chat/providers/firm/providers.dart';
import 'package:pronto_chat/services/db_service.dart';
import 'package:pronto_chat/services/notices_service.dart';
import 'package:pronto_chat/theme/pc_tokens.dart';
import 'package:pronto_chat/widgets/chat/message_bubble_widget.dart';
import 'package:pronto_chat/widgets/chat/unified_chat_view.dart';
import 'package:pronto_chat/widgets/notices/notices_feed_view.dart';

double _relativeLuminance(Color c) {
  double linear(double channel) {
    return channel <= 0.03928
        ? channel / 12.92
        : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  }

  final r = linear(c.r);
  final g = linear(c.g);
  final b = linear(c.b);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

double _contrastRatio(Color fg, Color bg) {
  final l1 = _relativeLuminance(fg);
  final l2 = _relativeLuminance(bg);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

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

  group('Phase 4 Typography & Light Mode Polish', () {
    test('buildLightTheme sets zero-latency fallback fonts and tabular figures',
        () {
      final theme = PcThemeBuilder.buildLightTheme(
        primaryColor: const Color(0xFF059669),
      );
      expect(theme.textTheme.headlineSmall?.fontFamilyFallback, isNotEmpty);
      expect(theme.textTheme.bodyMedium?.fontFamilyFallback, isNotEmpty);
      expect(theme.textTheme.labelSmall?.fontFeatures, isNotEmpty);
      expect(theme.textTheme.bodySmall?.fontFeatures, isNotEmpty);
    });

    test('text tokens meet WCAG AA (4.5:1) across tinted light surfaces', () {
      const seeds = [
        Color(0xFF2563EB),
        Color(0xFF059669),
        Color(0xFF1E293B),
        Color(0xFF7C3AED),
        Color(0xFFFACC15),
      ];

      for (final seed in seeds) {
        final tokens = PcTokens.light(primaryColor: seed);
        for (final bg in [tokens.canvas, tokens.surface, tokens.surfaceSubtle]) {
          expect(
            _contrastRatio(tokens.textPrimary, bg),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrastRatio(tokens.textSecondary, bg),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrastRatio(tokens.textMuted, bg),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    });
  });

  group('Phase 4 Chat Swipe-to-Reply & Emoji Reactions', () {
    test('ChatMessage parses, omits when empty, and copies reactions cleanly',
        () {
      final emptyMsg = ChatMessage.fromMap({
        'senderId': 'u1',
        'senderName': 'Alex',
        'text': 'Hello',
        'timestamp': 1700000000000,
      }, 'm1');
      expect(emptyMsg.reactions, isEmpty);
      expect(emptyMsg.toMap().containsKey('reactions'), isFalse);

      final reacted = ChatMessage.fromMap({
        'senderId': 'u1',
        'senderName': 'Alex',
        'text': 'Hello',
        'timestamp': 1700000000000,
        'reactions': {'u2': '👍', 'u3': '❤️'},
      }, 'm2');
      expect(reacted.reactions, {'u2': '👍', 'u3': '❤️'});
      expect(reacted.toMap()['reactions'], {'u2': '👍', 'u3': '❤️'});

      final updated = reacted.copyWith(reactions: {'u2': '🎉'});
      expect(updated.reactions, {'u2': '🎉'});
    });

    testWidgets(
        'MessageBubbleWidget has tuned swipe-to-reply, zero chips when empty, and interactive 6-emoji reactions',
        (tester) async {
      ChatMessage? repliedMessage;
      String? toggledEmoji;

      final plainMsg = ChatMessage(
        messageId: 'm_plain',
        senderId: 'u2',
        senderName: 'Sam',
        text: 'Morning team!',
        timestamp: DateTime(2026, 12, 1, 9, 30),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: PcThemeBuilder.buildLightTheme(
            primaryColor: const Color(0xFF2563EB),
          ),
          home: Scaffold(
            body: MessageBubbleWidget(
              message: plainMsg,
              isMine: false,
              isDirectChat: false,
              showReadReceipts: false,
              isConsecutive: false,
              primaryColor: const Color(0xFF2563EB),
              canPin: false,
              currentUid: 'u1',
              onReply: (m) => repliedMessage = m,
              onToggleReaction: (_, emoji) => toggledEmoji = emoji,
              onPin: (_, _) {},
              onEdit: (_) {},
              onDelete: (_) {},
              onJumpToQuoted: (_) {},
            ),
          ),
        ),
      );

      // Zero reaction chips on unreacted bubble
      for (final emoji in DBService.allowedChatReactions) {
        expect(find.text(emoji), findsNothing);
      }

      // Verify tuned Dismissible parameters
      final dismissible = tester.widget<Dismissible>(find.byType(Dismissible));
      expect(dismissible.dismissThresholds[DismissDirection.startToEnd], 0.22);
      expect(dismissible.movementDuration, const Duration(milliseconds: 160));
      expect(repliedMessage, isNull);

      // Long-press opens reaction picker + Reply sheet
      await tester.longPress(find.text('Morning team!'));
      await tester.pumpAndSettle();

      for (final emoji in DBService.allowedChatReactions) {
        expect(find.text(emoji), findsOneWidget);
      }

      await tester.tap(find.text('❤️'));
      await tester.pumpAndSettle();
      expect(toggledEmoji, '❤️');

      // Now render message with existing reactions and verify grouped counts & tap toggle
      final reactedMsg = plainMsg.copyWith(
        reactions: {'u2': '👍', 'u3': '👍', 'u1': '❤️'},
      );

      toggledEmoji = null;
      await tester.pumpWidget(
        MaterialApp(
          theme: PcThemeBuilder.buildLightTheme(
            primaryColor: const Color(0xFF2563EB),
          ),
          home: Scaffold(
            body: MessageBubbleWidget(
              message: reactedMsg,
              isMine: false,
              isDirectChat: false,
              showReadReceipts: false,
              isConsecutive: false,
              primaryColor: const Color(0xFF2563EB),
              canPin: false,
              currentUid: 'u1',
              onReply: (m) => repliedMessage = m,
              onToggleReaction: (_, emoji) => toggledEmoji = emoji,
              onPin: (_, _) {},
              onEdit: (_) {},
              onDelete: (_) {},
              onJumpToQuoted: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('👍'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('❤️'), findsOneWidget);

      await tester.tap(find.text('👍'));
      await tester.pump();
      expect(toggledEmoji, '👍');
    });
  });

  group('Phase 4 Zero-Read First Week Checklist', () {
    final firm = Firm(
      firmId: 'firm_1',
      name: 'Apex Legal',
      primaryColor: '#2563EB',
      adminId: 'admin_1',
      createdAt: DateTime(2026, 1, 1),
    );

    NoticeModel sampleNotice({required String id}) => NoticeModel(
          id: id,
          type: NoticeType.announcement,
          title: 'Welcome Policy',
          body: 'Read carefully.',
          audienceKeys: const ['all'],
          audienceNames: const ['Everyone'],
          authorId: 'admin_1',
          authorName: 'Jordan',
          authorLabel: 'Admin',
          createdAt: DateTime.now(),
        );

    testWidgets('hides checklist for tenured members (> 7 days)',
        (tester) async {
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
            memberStream: Stream.value(
              Membership(
                membershipId: 'u1',
                uid: 'u1',
                firmId: 'firm_1',
                role: MembershipRole.employee,
                status: MembershipStatus.active,
                joinedAt: DateTime.now().subtract(const Duration(days: 10)),
              ),
            ),
            mentionsStream: Stream.value(const []),
            awaitingPollsLoader: () async => const [],
            noticeUserStateStream: Stream.value(NoticeUserState.empty),
            noticesStreamFactory: (_) => Stream.value(
              NoticeFeedSnapshot(
                notices: [sampleNotice(id: 'n1')],
                isFromCache: false,
                hasRawMore: false,
                updatedAt: DateTime.now(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('First Week Checklist'), findsNothing);
    });

    testWidgets(
        'renders checklist within first 7 days, tracks steps & dismissal',
        (tester) async {
      int? navigatedTab;
      ActiveChatSelection? openedChat;
      final completedSteps = <String>[];
      var dismissed = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: PcThemeBuilder.buildLightTheme(
            primaryColor: const Color(0xFF2563EB),
          ),
          home: EmployeeHomeTab(
            uid: 'u1',
            userName: 'Alex Morgan',
            firm: firm,
            onNavigateToTab: (idx) => navigatedTab = idx,
            onOpenChat: (sel) => openedChat = sel,
            onFirstWeekStepDone: completedSteps.add,
            onDismissFirstWeek: () => dismissed = true,
            memberStream: Stream.value(
              Membership(
                membershipId: 'u1',
                uid: 'u1',
                firmId: 'firm_1',
                role: MembershipRole.employee,
                status: MembershipStatus.active,
                joinedAt: DateTime.now().subtract(const Duration(days: 2)),
              ),
            ),
            mentionsStream: Stream.value(const []),
            awaitingPollsLoader: () async => const [],
            noticeUserStateStream: Stream.value(NoticeUserState.empty),
            noticesStreamFactory: (_) => Stream.value(
              NoticeFeedSnapshot(
                notices: [sampleNotice(id: 'n1')],
                isFromCache: false,
                hasRawMore: false,
                updatedAt: DateTime.now(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('First Week Checklist'), findsOneWidget);
      expect(find.text('0 of 4 completed'), findsOneWidget);
      expect(find.text('Review unread notices'), findsOneWidget);
      expect(find.text('Browse Staff Directory'), findsOneWidget);
      expect(find.text('Say hello in team chat'), findsOneWidget);
      expect(find.text('Check your profile'), findsOneWidget);

      await tester.tap(find.text('Browse Staff Directory'));
      await tester.pump();
      expect(completedSteps, contains('directory'));
      expect(navigatedTab, 2);
      expect(find.text('1 of 4 completed'), findsOneWidget);

      await tester.tap(find.text('Say hello in team chat'));
      await tester.pump();
      expect(completedSteps, contains('chat'));
      expect(openedChat?.kind, UnifiedChatKind.general);
      expect(openedChat?.conversationId, 'firm_1');
      expect(find.text('2 of 4 completed'), findsOneWidget);

      await tester.tap(find.text('Dismiss'));
      await tester.pump();
      expect(dismissed, isTrue);
      expect(find.text('First Week Checklist'), findsNothing);
    });
  });

  group('Phase 4 Dark Mode, DM Store Routing & Notices Diagnostics', () {
    test('dark theme tokens meet WCAG AA (4.5:1) across dark surfaces', () {
      const seeds = [
        Color(0xFF2563EB),
        Color(0xFF059669),
        Color(0xFF1E293B),
        Color(0xFF7C3AED),
        Color(0xFFFACC15),
      ];

      for (final seed in seeds) {
        final tokens = PcTokens.dark(primaryColor: seed);
        final darkTheme = PcThemeBuilder.buildDarkTheme(primaryColor: seed);
        expect(darkTheme.brightness, Brightness.dark);
        for (final bg in [tokens.canvas, tokens.surface, tokens.surfaceSubtle]) {
          expect(
            _contrastRatio(tokens.textPrimary, bg),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrastRatio(tokens.textSecondary, bg),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrastRatio(tokens.textMuted, bg),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    });

    testWidgets('EmployeeProfileTab toggles employeeThemeModeProvider dark mode',
        (tester) async {
      final firm = Firm(
        firmId: 'firm_1',
        name: 'Apex Legal',
        primaryColor: '#2563EB',
        adminId: 'admin_1',
        createdAt: DateTime(2026, 1, 1),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (context, ref, _) {
              final mode = ref.watch(employeeThemeModeProvider);
              return MaterialApp(
                theme: PcThemeBuilder.buildLightTheme(),
                darkTheme: PcThemeBuilder.buildDarkTheme(),
                themeMode: mode,
                home: EmployeeProfileTab(
                  uid: 'u1',
                  userName: 'Alex Morgan',
                  email: 'alex@apex.com',
                  firm: firm,
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();

      expect(container.read(employeeThemeModeProvider), ThemeMode.light);
      expect(find.text('Dark Mode'), findsOneWidget);
      expect(find.text('Light theme enabled'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Dark Mode'), 120);
      await tester.tap(find.text('Dark Mode'));
      await tester.pump();

      expect(container.read(employeeThemeModeProvider), ThemeMode.dark);
      expect(find.text('Dark theme enabled'), findsOneWidget);
    });

    test(
        'UnifiedChatView routes direct chats to legacy Conversations store while channels keep firmId',
        () {
      expect(
        UnifiedChatView.resolveMessageStoreFirmId(
          UnifiedChatKind.direct,
          'firm_1',
        ),
        isNull,
      );
      expect(
        UnifiedChatView.resolveMessageStoreFirmId(
          UnifiedChatKind.allStaff,
          'firm_1',
        ),
        'firm_1',
      );
      expect(
        UnifiedChatView.resolveMessageStoreFirmId(
          UnifiedChatKind.department,
          'firm_1',
        ),
        'firm_1',
      );
      expect(
        UnifiedChatView.resolveMessageStoreFirmId(
          UnifiedChatKind.general,
          'firm_1',
        ),
        'firm_1',
      );
    });

    testWidgets(
        'NoticesFeedView displays actionable error detail and recovers on Retry',
        (tester) async {
      final firm = Firm(
        firmId: 'firm_1',
        name: 'Apex Legal',
        primaryColor: '#2563EB',
        adminId: 'admin_1',
        createdAt: DateTime(2026, 1, 1),
      );
      var attempt = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: PcThemeBuilder.buildLightTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: NoticesFeedView(
                firm: firm,
                uid: 'u1',
                userName: 'Alex Morgan',
                userRole: 'employee',
                userStateStream: Stream.value(NoticeUserState.empty),
                noticesStreamFactory: (_) {
                  attempt++;
                  if (attempt == 1) {
                    return Stream.error(
                      Exception('[cloud_firestore/permission-denied] Denied'),
                    );
                  }
                  return Stream.value(
                    NoticeFeedSnapshot(
                      notices: [
                        NoticeModel(
                          id: 'n1',
                          type: NoticeType.announcement,
                          title: 'Recovered Notice',
                          body: 'Loaded after retry.',
                          audienceKeys: const ['all'],
                          audienceNames: const ['Everyone'],
                          authorId: 'admin_1',
                          authorName: 'Jordan',
                          authorLabel: 'Admin',
                          createdAt: DateTime.now(),
                        ),
                      ],
                      isFromCache: false,
                      hasRawMore: false,
                      updatedAt: DateTime.now(),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Could not load notices'), findsOneWidget);
      expect(
        find.textContaining('Permission denied while reading notices'),
        findsOneWidget,
      );

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('Recovered Notice'), findsOneWidget);
    });

    test('legacyAudienceKeysForUser returns strict firm/dept fallback keys', () {
      expect(NoticesService.legacyAudienceKeysForUser(), ['firm']);
      expect(
        NoticesService.legacyAudienceKeysForUser(departmentId: 'eng'),
        ['firm', 'dept:eng'],
      );
    });
  });
}
