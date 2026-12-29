import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:go_router/go_router.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import '../providers/admin/admin_workspace_nav_provider.dart';
import '../providers/firm/providers.dart';
import '../providers/deep_link_provider.dart';
import '../services/navigation_service.dart';
import '../theme/admin_theme_provider.dart';

// Screens
import '../screens/auth/splash_screen.dart';
import '../screens/auth/welcome_screen.dart';
import '../screens/auth/sign_in_screen.dart';
import '../screens/auth/join_screen.dart';
import '../screens/auth/access_revoked_screen.dart';
import '../screens/auth/firm_suspended_screen.dart';
import '../screens/auth/select_firm_screen.dart';
import '../screens/auth/no_access_screen.dart';
import '../pages/register_firm_page.dart';
import '../pages/home_page.dart';
import '../pages/search_page.dart';
import '../screens/employee/firm_chat_screen.dart';
import '../screens/employee/pending_approval_screen.dart';
import '../screens/employee/mentions_screen.dart';
import '../screens/notices/notice_route_screen.dart';
import '../screens/admin/admin_shell.dart';
import '../screens/admin/tabs/dashboard_tab.dart';
import '../screens/admin/tabs/onboarding_tab.dart';
import '../screens/admin/tabs/notices_groups_tab.dart';
import '../screens/admin/tabs/customization_tab.dart';

/// Reactive notifier that informs GoRouter only when routing-relevant auth
/// or membership fields (`uid`, `exists`, `firmId`, `role`, `status`) actually change,
/// preventing spurious route rebuilds during background token refreshes.
class RouterNotifier extends ChangeNotifier {
  final Ref _ref;
  StreamSubscription<User?>? _authSub;
  String? _lastUid;
  String? _lastMembershipSig;

  RouterNotifier(this._ref) {
    try {
      _lastUid = FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      _lastUid = null;
    }

    // 1. Listen to Firebase Auth user UID transitions (login / logout)
    _authSub = FirebaseAuth.instance.authStateChanges().listen((user) {
      final nextUid = user?.uid;
      if (nextUid != _lastUid) {
        _lastUid = nextUid;
        notifyListeners();
      }
    });

    // 2. Listen to membership routing-field changes in Riverpod
    _ref.listen<AsyncValue<DocumentSnapshot<Map<String, dynamic>>?>>(
      myMembershipStreamProvider,
      (previous, next) {
        final sig = _signatureFor(next);
        if (sig != _lastMembershipSig) {
          _lastMembershipSig = sig;
          notifyListeners();
        }
      },
    );
  }

  static String _signatureFor(
    AsyncValue<DocumentSnapshot<Map<String, dynamic>>?> asyncDoc,
  ) {
    if (asyncDoc.isLoading && asyncDoc.value == null) return 'loading';
    if (asyncDoc.hasError && asyncDoc.value == null) return 'error';
    final doc = asyncDoc.value;
    if (doc == null || !doc.exists) return 'none';
    final d = doc.data() ?? const <String, dynamic>{};
    return 'doc:${d['firmId'] ?? ''}:${d['role'] ?? ''}:${d['status'] ?? ''}';
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }
}

final routerNotifierProvider = Provider<RouterNotifier>((ref) {
  final notifier = RouterNotifier(ref);
  ref.onDispose(() => notifier.dispose());
  return notifier;
});

/// Centralized Router configuration for ProntoChat.
/// Implements unified redirect state machine across Mobile and Web.
final goRouterProvider = Provider<GoRouter>((ref) {
  final routerNotifier = ref.watch(routerNotifierProvider);

  final router = GoRouter(
    navigatorKey: NavigationService.instance.navigatorKey,
    initialLocation: '/splash',
    refreshListenable: routerNotifier,
    routes: [
      GoRoute(
        path: '/splash',
        builder: (context, state) => const SplashScreen(),
      ),
      GoRoute(
        path: '/welcome',
        builder: (context, state) => const WelcomeScreen(),
      ),
      GoRoute(
        path: '/sign-in',
        builder: (context, state) => const SignInScreen(),
      ),
      GoRoute(
        path: '/login',
        redirect: (context, state) => '/sign-in',
      ),
      GoRoute(
        path: '/join',
        builder: (context, state) {
          final firmId = state.uri.queryParameters['firmId'];
          final code = state.uri.queryParameters['code'];
          return JoinScreen(initialFirmId: firmId, initialCode: code);
        },
      ),
      GoRoute(
        path: '/employee-onboarding',
        redirect: (context, state) {
          final firmId = state.uri.queryParameters['firmId'] ?? '';
          return '/join?firmId=$firmId';
        },
      ),
      GoRoute(
        path: '/register-firm',
        builder: (context, state) => const RegisterFirmPage(),
      ),
      GoRoute(
        path: '/home',
        builder: (context, state) => const HomePage(),
      ),
      GoRoute(
        path: '/admin/chat',
        builder: (context, state) => Consumer(
          builder: (context, chatRef, _) {
            final adminTheme = chatRef.watch(adminThemeProvider);
            return Theme(
              data: adminTheme,
              child: const HomePage(isAdminWebSession: true),
            );
          },
        ),
      ),
      GoRoute(
        path: '/admin-dashboard',
        redirect: (context, state) => '/admin/dashboard',
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) => AdminShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/admin/dashboard',
                builder: (context, state) => const DashboardTab(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/admin/onboarding',
                builder: (context, state) {
                  final filter = state.uri.queryParameters['filter'];
                  return OnboardingTab(initialFilter: filter);
                },
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/admin/notices',
                builder: (context, state) => const NoticesGroupsTab(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/admin/brand',
                builder: (context, state) => const CustomizationTab(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/access-revoked',
        builder: (context, state) => const AccessRevokedScreen(),
      ),
      GoRoute(
        path: '/firm-suspended',
        builder: (context, state) => const FirmSuspendedScreen(),
      ),
      GoRoute(
        path: '/select-firm',
        builder: (context, state) => const SelectFirmScreen(),
      ),
      GoRoute(
        path: '/no-access',
        builder: (context, state) => const NoAccessScreen(),
      ),
      GoRoute(
        path: '/pending-approval',
        builder: (context, state) {
          final firmId = state.uri.queryParameters['firmId'] ?? '';
          final uid = state.uri.queryParameters['uid'] ?? '';
          return PendingApprovalScreen(firmId: firmId, uid: uid);
        },
      ),
      GoRoute(
        path: '/search',
        builder: (context, state) => const UserSearchPage(),
      ),
      GoRoute(
        path: '/firm-chat',
        builder: (context, state) {
          final firmId = state.uri.queryParameters['firmId'] ?? '';
          final uid = state.uri.queryParameters['uid'] ?? '';
          final name = state.uri.queryParameters['name'] ?? '';
          return FirmChatScreen(
            firmId: firmId,
            uid: uid,
            name: name,
          );
        },
      ),
      GoRoute(
        path: '/mentions',
        builder: (context, state) {
          final firmId = state.uri.queryParameters['firmId'] ?? '';
          final uid = state.uri.queryParameters['uid'] ?? (FirebaseAuth.instance.currentUser?.uid ?? '');
          final userName = state.uri.queryParameters['name'] ?? (FirebaseAuth.instance.currentUser?.displayName ?? 'You');
          return MentionsScreen(
            firmId: firmId,
            uid: uid,
            userName: userName,
          );
        },
      ),
      GoRoute(
        path: '/notice/:noticeId',
        builder: (context, state) {
          final noticeId = state.pathParameters['noticeId'] ?? '';
          final firmId = state.uri.queryParameters['firmId'];
          return NoticeRouteScreen(
            noticeId: noticeId,
            firmId: firmId,
          );
        },
      ),
    ],

    // ── Single Centralized Redirect State Machine ───────────────────────────
    redirect: (BuildContext context, GoRouterState state) {
      final authUser = FirebaseAuth.instance.currentUser;
      final path = state.uri.path;

      // 1. SIGNED-OUT STATE
      if (authUser == null) {
        if (kIsWeb) {
          if (path == '/sign-in' || path == '/register-firm') {
            return null;
          }
          return '/sign-in';
        } else {
          // Mobile only allows: /welcome, /sign-in, /join
          if (path == '/welcome' || path == '/sign-in' || path == '/join') {
            return null;
          }
          return '/welcome';
        }
      }

      // 2. SIGNED-IN STATE
      // Resolve membership
      final membershipAsync = ref.read(myMembershipStreamProvider);
      final membershipDoc = membershipAsync.value;

      // If membership stream is still loading on initial launch, stay on splash
      if (membershipDoc == null && membershipAsync.isLoading) {
        return path == '/splash' ? null : '/splash';
      }

      // No membership found
      if (membershipDoc == null || !membershipDoc.exists) {
        if (kIsWeb && path == '/register-firm') {
          return null; // Allow admin in wizard to complete firm creation
        }
        if (path == '/join') {
          return null; // Allow onboarding with code
        }
        return path == '/no-access' ? null : '/no-access';
      }

      final data = membershipDoc.data() ?? {};
      final status = (data['status'] as String? ?? 'active').toLowerCase();
      final role = (data['role'] as String? ?? 'employee').toLowerCase();
      final firmId = data['firmId'] as String? ?? '';

      // Check if access was revoked
      if (status == 'revoked') {
        return path == '/access-revoked' ? null : '/access-revoked';
      }

      // Check if pending approval
      if (status == 'pending') {
        return path == '/pending-approval'
            ? null
            : '/pending-approval?firmId=$firmId&uid=${authUser.uid}';
      }

      // Preload firm details reactively if needed
      if (firmId.isNotEmpty) {
        final currentFirm = ref.read(currentFirmProvider);
        if (currentFirm == null || currentFirm.firmId != firmId) {
          Future.microtask(() {
            ref.read(firmNotifierProvider.notifier).loadFirm(firmId);
          });
        }

        // Check if firm is suspended
        if (currentFirm != null && currentFirm.isSuspended) {
          return path == '/firm-suspended' ? null : '/firm-suspended';
        }
      }

      // User has active membership:
      final isAuthScreen = path == '/welcome' ||
          path == '/sign-in' ||
          path == '/login' ||
          path == '/splash' ||
          path == '/no-access' ||
          path == '/pending-approval';

      if (isAuthScreen) {
        if (kIsWeb && (role == 'admin' || role == 'super_admin')) {
          return '/admin/dashboard';
        }
        return '/home';
      }

      // Guard /admin routes on mobile (mobile is strictly for employees)
      if (!kIsWeb && (path.startsWith('/admin') || path == '/admin-dashboard')) {
        return '/home';
      }

      // Guard /admin routes on web for non-admins
      if (path.startsWith('/admin') && role != 'admin' && role != 'super_admin') {
        return '/home';
      }

      // Route Web Admins entering /home into /admin/chat so theme, back-to-admin
      // navigation, and preserved conversation state remain unified.
      if (kIsWeb && (role == 'admin' || role == 'super_admin') && path == '/home') {
        return '/admin/chat';
      }

      // Remember the last visited Admin Hub page so "Back to Admin Hub" returns there.
      if (kIsWeb &&
          (role == 'admin' || role == 'super_admin') &&
          path.startsWith('/admin') &&
          !path.startsWith('/admin/chat')) {
        final fullRoute = state.uri.toString();
        Future.microtask(() {
          ref.read(adminWorkspaceNavProvider.notifier).recordAdminRoute(fullRoute);
        });
      }

      // Backward compatibility redirect for legacy admin dashboard path
      if (path == '/admin-dashboard') {
        return '/admin/dashboard';
      }

      // Guard /register-firm on mobile
      if (!kIsWeb && path == '/register-firm') {
        return '/home';
      }

      return null;
    },
  );

  // Deep Link listener for QR scans or universal links
  ref.listen<AsyncValue<String>>(firmIdFromLinkProvider, (previous, next) {
    final firmId = next.value;
    if (firmId != null && firmId.isNotEmpty) {
      router.push('/join?firmId=$firmId');
    }
  });

  // NavigationService delegates
  NavigationService.instance.onNavigateTo = (routeName) async {
    router.push(routeName);
  };
  NavigationService.instance.onNavigateToReplacement = (routeName) async {
    router.go(routeName);
  };

  return router;
});

/// Observer for deep-link updates
class AppRouteObserver extends ProviderObserver {
  @override
  void didUpdateProvider(
    ProviderBase<Object?> provider,
    Object? previousValue,
    Object? newValue,
    ProviderContainer container,
  ) {
    if (provider == firmIdFromLinkProvider) {
      final next = newValue as AsyncValue<String>;
      final firmId = next.value;
      if (firmId != null && firmId.isNotEmpty) {
        container.read(goRouterProvider).push('/join?firmId=$firmId');
      }
    }
  }
}
