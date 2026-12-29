import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pronto_chat/models/active_chat_selection.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/providers/admin/admin_workspace_nav_provider.dart';
import 'package:pronto_chat/providers/firm/providers.dart';
import 'package:pronto_chat/screens/admin/admin_shell.dart';
import 'package:pronto_chat/theme/admin_theme_provider.dart';
import 'package:pronto_chat/theme/pc_tokens.dart';
import 'package:pronto_chat/theme/pronto_palette_engine.dart';
import 'package:pronto_chat/theme/pronto_tokens.dart';
import 'package:pronto_chat/widgets/chat/unified_chat_view.dart';

void main() {
  group('Task 2 - AdminWorkspaceNavNotifier State Preservation', () {
    test('Preserves lastAdminRoute (including query params) and ignores /admin/chat', () {
      final notifier = AdminWorkspaceNavNotifier();
      expect(notifier.state.lastAdminRoute, equals('/admin/dashboard'));
      expect(notifier.state.activeWorkspaceTab, equals(1));

      notifier.recordAdminRoute('/admin/onboarding?filter=pending');
      expect(
        notifier.state.lastAdminRoute,
        equals('/admin/onboarding?filter=pending'),
      );

      // Navigating into /admin/chat must NOT overwrite lastAdminRoute
      notifier.recordAdminRoute('/admin/chat');
      expect(
        notifier.state.lastAdminRoute,
        equals('/admin/onboarding?filter=pending'),
      );

      // Non-admin paths are ignored
      notifier.recordAdminRoute('/sign-in');
      expect(
        notifier.state.lastAdminRoute,
        equals('/admin/onboarding?filter=pending'),
      );
    });

    test('Preserves active conversation and workspace tab across round-trips', () {
      final notifier = AdminWorkspaceNavNotifier();
      final dmSelection = const ActiveChatSelection(
        kind: UnifiedChatKind.direct,
        conversationId: 'admin1_emp2',
        title: 'Sarah Mensah',
        subtitle: 'Direct Message',
        otherUserId: 'emp2',
      );

      notifier.setActiveChat(dmSelection);
      expect(notifier.state.activeChat?.conversationId, equals('admin1_emp2'));
      expect(notifier.state.activeChat?.title, equals('Sarah Mensah'));
      expect(notifier.state.activeWorkspaceTab, equals(1));

      notifier.setWorkspaceTab(4); // Mentions
      expect(notifier.state.activeWorkspaceTab, equals(4));
      // Active conversation remains remembered when switching back to Messages
      expect(notifier.state.activeChat?.conversationId, equals('admin1_emp2'));

      notifier.resetForFirmSwitch();
      expect(notifier.state.activeChat, isNull);
      expect(notifier.state.lastAdminRoute, equals('/admin/dashboard'));
    });
  });

  group('Task 2 - Admin Harmony Theme Continuity into Team Chat', () {
    test('ProntoPaletteEngine attaches matching PcTokens extension in light and dark modes', () {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        final spec = ProntoPaletteEngine.build(
          seedColor: const Color(0xFF059669),
          themeId: ProntoThemeId.harmony,
          brightness: brightness,
        );

        final pcTokens = spec.themeData.extension<PcTokens>();
        expect(pcTokens, isNotNull);
        expect(pcTokens!.canvas, equals(spec.tokens.pageBg));
        expect(pcTokens.surface, equals(spec.tokens.cardBg));
        expect(pcTokens.railBg, equals(spec.tokens.sidebarBg));
        expect(pcTokens.primary, equals(spec.colorScheme.primary));
      }
    });
  });

  group('Task 2 - AdminShell <-> Team Chat Web Navigation & Unread Badge', () {
    testWidgets(
      'AdminShell renders badged Team Chat entry, navigates to /admin/chat, and returns to exact last Admin page with conversation preserved',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final firm = Firm(
          firmId: 'firm_yagami',
          name: 'Yagami Corporations',
          primaryColor: '#059669',
          themeId: 'harmony',
        );

        final router = GoRouter(
          initialLocation: '/admin/dashboard',
          routes: [
            StatefulShellRoute.indexedStack(
              builder: (context, state, navigationShell) =>
                  AdminShell(navigationShell: navigationShell),
              branches: [
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/admin/dashboard',
                      builder: (_, _) => const Center(
                        child: Text('ADMIN_DASHBOARD_VIEW'),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/admin/onboarding',
                      builder: (_, _) => const Center(
                        child: Text('ADMIN_ONBOARDING_VIEW'),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/admin/notices',
                      builder: (_, _) => const Center(
                        child: Text('ADMIN_NOTICES_VIEW'),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/admin/brand',
                      builder: (_, _) => const Center(
                        child: Text('ADMIN_BRAND_VIEW'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            GoRoute(
              path: '/admin/chat',
              builder: (context, _) => Consumer(
                builder: (ctx, ref, _) {
                  final theme = ref.watch(adminThemeProvider);
                  final nav = ref.watch(adminWorkspaceNavProvider);
                  return Theme(
                    data: theme,
                    child: Scaffold(
                      body: Column(
                        children: [
                          Text(
                            'ACTIVE_CHAT:${nav.activeChat?.conversationId ?? "general"}',
                          ),
                          ElevatedButton(
                            key: const ValueKey('select_all_staff_btn'),
                            onPressed: () {
                              ref
                                  .read(adminWorkspaceNavProvider.notifier)
                                  .setActiveChat(ActiveChatSelection.allStaff());
                            },
                            child: const Text('Select #all-staff'),
                          ),
                          ElevatedButton(
                            key: const ValueKey('back_to_admin_btn'),
                            onPressed: () {
                              ctx.go(
                                ref
                                    .read(adminWorkspaceNavProvider)
                                    .lastAdminRoute,
                              );
                            },
                            child: const Text('Back to Admin Hub'),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              currentFirmProvider.overrideWithValue(firm),
              adminChatUnreadCountProvider
                  .overrideWith((ref) => Stream<int>.value(5)),
            ],
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Verify persistent Team Chat entry and live unread badge (5) in AdminShell
        expect(find.text('ADMIN_DASHBOARD_VIEW'), findsOneWidget);
        expect(find.text('Team Chat'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('admin_team_chat_unread_badge')),
          findsOneWidget,
        );
        expect(find.text('5'), findsOneWidget);

        // 2. Navigate to Onboarding tab first
        await tester.tap(find.text('Onboarding'));
        await tester.pumpAndSettle();
        expect(find.text('ADMIN_ONBOARDING_VIEW'), findsOneWidget);

        // 3. Click persistent Team Chat entry -> enters /admin/chat and records /admin/onboarding
        await tester.tap(
          find.byKey(const ValueKey('admin_open_team_chat_entry')),
        );
        await tester.pumpAndSettle();
        expect(find.text('ACTIVE_CHAT:general'), findsOneWidget);

        // 4. Select #all-staff inside Team Chat
        await tester.tap(find.byKey(const ValueKey('select_all_staff_btn')));
        await tester.pumpAndSettle();
        expect(find.text('ACTIVE_CHAT:all_staff'), findsOneWidget);

        // 5. Click Back to Admin Hub -> returns directly to /admin/onboarding (NOT /admin/dashboard!)
        await tester.tap(find.byKey(const ValueKey('back_to_admin_btn')));
        await tester.pumpAndSettle();
        expect(find.text('ADMIN_ONBOARDING_VIEW'), findsOneWidget);

        // 6. Re-open Team Chat -> #all-staff is still preserved!
        await tester.tap(
          find.byKey(const ValueKey('admin_open_team_chat_entry')),
        );
        await tester.pumpAndSettle();
        expect(find.text('ACTIVE_CHAT:all_staff'), findsOneWidget);
      },
    );
  });
}
