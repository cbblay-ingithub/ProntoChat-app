import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pronto_chat/pages/register_firm_page.dart';
import 'package:pronto_chat/theme/pc_tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();

  setUpAll(() async {
    await Firebase.initializeApp();
  });

  group('RegisterFirmPage Email Validation', () {
    test('rejects empty, malformed, and disposable emails and accepts corporate emails', () {
      expect(RegisterFirmPage.validateCorporateEmail(''), isNotNull);
      expect(RegisterFirmPage.validateCorporateEmail('admin@'), isNotNull);
      expect(RegisterFirmPage.validateCorporateEmail('admin@company'), isNotNull);
      expect(
        RegisterFirmPage.validateCorporateEmail('founder@mailinator.com'),
        contains('Disposable'),
      );
      expect(
        RegisterFirmPage.validateCorporateEmail('founder@tempmail.com'),
        contains('Disposable'),
      );
      expect(
        RegisterFirmPage.validateCorporateEmail('Admin@AcmeCorp.com'),
        isNull,
      );
    });
  });

  testWidgets('Mobile guard renders Web Only Feature screen when not on web',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: PcThemeBuilder.buildLightTheme(),
          home: const RegisterFirmPage(),
        ),
      ),
    );

    expect(find.text('Web Only Feature'), findsOneWidget);
    expect(find.text('Back to Welcome'), findsOneWidget);
  });

  testWidgets(
      '4-Step Web OTP Firm Registration Wizard validates inputs, handles 6-digit paste, and completes provisioning',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    String? sentEmail;
    String? sentFirmName;
    String? verifiedOtp;
    Map<String, dynamic>? completedPayload;

    final router = GoRouter(
      initialLocation: '/register-firm',
      routes: [
        GoRoute(
          path: '/register-firm',
          builder: (_, _) => RegisterFirmPage(
            forceWebLayout: true,
            onSendOtp: ({
              required email,
              required adminName,
              required firmName,
              required primaryColor,
            }) async {
              sentEmail = email;
              sentFirmName = firmName;
              return {
                'success': true,
                'expiresInSeconds': 600,
                'cooldownSeconds': 60,
              };
            },
            onVerifyOtp: ({required email, required otp}) async {
              verifiedOtp = otp;
              if (otp == '482910') {
                return {
                  'success': true,
                  'verified': true,
                  'verificationToken': 'signed_tok_123',
                };
              }
              return {
                'success': false,
                'error': 'Incorrect code. 4 attempts remaining.',
              };
            },
            onCompleteRegistration: ({
              required email,
              required adminName,
              required firmName,
              required primaryColor,
              required themeId,
              required termsAccepted,
              password,
              verificationToken,
              useCurrentAuthBearer = false,
            }) async {
              completedPayload = {
                'email': email,
                'adminName': adminName,
                'firmName': firmName,
                'primaryColor': primaryColor,
                'themeId': themeId,
                'termsAccepted': termsAccepted,
                'verificationToken': verificationToken,
              };
              return {
                'success': true,
                'firmId': '',
                'uid': 'uid_admin_1',
              };
            },
          ),
        ),
        GoRoute(
          path: '/admin/dashboard',
          builder: (_, _) => const Scaffold(body: Text('Admin Console Ready')),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          theme: PcThemeBuilder.buildLightTheme(),
          routerConfig: router,
        ),
      ),
    );

    // ── STEP 1: Firm Details & Harmony Theme ──────────────────────────────
    expect(find.text('Company Information'), findsOneWidget);
    await tester.tap(find.byKey(const Key('register_step1_next_button')));
    await tester.pump();
    expect(find.text('Please enter your firm name'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('register_firm_name_field')),
      'Apex Legal Partners',
    );
    await tester.tap(find.text('Harmony · Analogous'));
    await tester.pump();

    await tester.tap(find.byKey(const Key('register_step1_next_button')));
    await tester.pump();

    // ── STEP 2: Administrator Account & Disposable Email Guard ───────────
    expect(find.text('Administrator Details'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('register_admin_name_field')),
      'Jordan Vance',
    );
    await tester.enterText(
      find.byKey(const Key('register_email_field')),
      'jordan@mailinator.com',
    );
    await tester.enterText(
      find.byKey(const Key('register_password_field')),
      'StrongPass!2026',
    );
    await tester.tap(find.byKey(const Key('register_send_otp_button')));
    await tester.pump();
    expect(
      find.text('Disposable email addresses cannot be used to register a firm'),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const Key('register_email_field')),
      'Jordan@ApexLegal.com',
    );
    await tester.tap(find.byKey(const Key('register_send_otp_button')));
    await tester.pump();

    expect(sentEmail, 'jordan@apexlegal.com');
    expect(sentFirmName, 'Apex Legal Partners');

    // ── STEP 3: 2D Illustration + 6-Digit OTP Entry & Paste ──────────────
    expect(find.text('Enter Your 6-Digit Verification Code'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(find.textContaining('Resend code in'), findsOneWidget);

    // Paste full 6-digit code into the first OTP box
    await tester.enterText(find.byKey(const Key('otp_digit_0')), '482910');
    await tester.pump();

    await tester.tap(find.byKey(const Key('register_verify_otp_button')));
    await tester.pump();
    expect(verifiedOtp, '482910');

    // ── STEP 4: Terms Acceptance & Final Provisioning ─────────────────────
    expect(find.text('Terms of Service & Plan'), findsOneWidget);
    expect(
      find.text('Verified administrator email: jordan@apexlegal.com'),
      findsOneWidget,
    );

    final completeBtnBefore = tester.widget<ElevatedButton>(
      find.byKey(const Key('register_complete_button')),
    );
    expect(completeBtnBefore.onPressed, isNull);

    await tester.tap(find.byKey(const Key('register_terms_checkbox')));
    await tester.pump();

    await tester.tap(find.byKey(const Key('register_complete_button')));
    await tester.pumpAndSettle();

    expect(completedPayload, isNotNull);
    expect(completedPayload!['email'], 'jordan@apexlegal.com');
    expect(completedPayload!['firmName'], 'Apex Legal Partners');
    expect(completedPayload!['themeId'], 'harmony');
    expect(completedPayload!['verificationToken'], 'signed_tok_123');
    expect(find.text('Admin Console Ready'), findsOneWidget);
  });
}
