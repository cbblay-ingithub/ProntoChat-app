import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart' as legacy_provider;

import '../providers/auth_provider.dart' as app_auth;
import '../providers/firm/providers.dart';
import '../services/api_service.dart';
import '../theme/pc_tokens.dart';

typedef SendOtpCallback = Future<Map<String, dynamic>> Function({
  required String email,
  required String adminName,
  required String firmName,
  required String primaryColor,
});

typedef VerifyOtpCallback = Future<Map<String, dynamic>> Function({
  required String email,
  required String otp,
});

typedef CompleteRegistrationCallback = Future<Map<String, dynamic>> Function({
  required String email,
  required String adminName,
  required String firmName,
  required String primaryColor,
  required String themeId,
  required bool termsAccepted,
  String? password,
  String? verificationToken,
  bool useCurrentAuthBearer,
});

/// Web Firm Registration Wizard (/register-firm)
/// Steps:
/// 1. Firm details (Firm Name, Brand Accent Color, Harmony Theme preset)
/// 2. Admin account (Full Name, Corporate Email, Password — no premature Auth user creation)
/// 3. 6-digit Email OTP verification (with bespoke 2D illustration, paste support, & cooldown)
/// 4. Trial plan summary & ToS -> Atomic server-side Auth + Firm + Channels provisioning.
class RegisterFirmPage extends ConsumerStatefulWidget {
  final bool forceWebLayout;
  final SendOtpCallback? onSendOtp;
  final VerifyOtpCallback? onVerifyOtp;
  final CompleteRegistrationCallback? onCompleteRegistration;

  const RegisterFirmPage({
    super.key,
    this.forceWebLayout = false,
    this.onSendOtp,
    this.onVerifyOtp,
    this.onCompleteRegistration,
  });

  static final RegExp _emailRegex = RegExp(
    r"^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)+$",
  );

  static const Set<String> _disposableDomains = {
    '10minutemail.com',
    'fakeinbox.com',
    'getnada.com',
    'guerrillamail.com',
    'maildrop.cc',
    'mailinator.com',
    'sharklasers.com',
    'temp-mail.org',
    'tempmail.com',
    'throwawaymail.com',
    'trashmail.com',
    'yopmail.com',
  };

  /// Validates corporate email syntax and rejects common disposable inbox domains.
  static String? validateCorporateEmail(String? raw) {
    final clean = (raw ?? '').trim().toLowerCase();
    if (clean.isEmpty) {
      return 'Please enter your corporate email';
    }
    if (clean.length > 254 || !_emailRegex.hasMatch(clean)) {
      return 'Please enter a valid email address';
    }
    final domain = clean.split('@').last;
    if (_disposableDomains.contains(domain)) {
      return 'Disposable email addresses cannot be used to register a firm';
    }
    return null;
  }

  @override
  ConsumerState<RegisterFirmPage> createState() => _RegisterFirmPageState();
}

class _RegisterFirmPageState extends ConsumerState<RegisterFirmPage> {
  static const List<({String id, String label, String subtitle})>
      _themeOptions = [
    (id: 'calm', label: 'Calm', subtitle: 'Monochromatic'),
    (id: 'harmony', label: 'Harmony', subtitle: 'Analogous'),
    (id: 'contrast', label: 'Contrast', subtitle: 'Complementary'),
    (id: 'balanced', label: 'Balanced', subtitle: 'Split-comp'),
    (id: 'playful', label: 'Playful', subtitle: 'Triadic'),
  ];

  int _currentStep = 0;

  // Form Keys & Controllers
  final _firmFormKey = GlobalKey<FormState>();
  final _adminFormKey = GlobalKey<FormState>();

  final _firmNameController = TextEditingController();
  final _adminNameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  // 6-Digit OTP Controllers & FocusNodes
  late final List<TextEditingController> _otpControllers =
      List.generate(6, (_) => TextEditingController());
  late final List<FocusNode> _otpFocusNodes =
      List.generate(6, (_) => FocusNode());

  Color _selectedColor = PcTokens.defaultBrandBlue;
  String _selectedThemeId = 'calm';
  bool _obscurePassword = true;
  bool _termsAccepted = false;
  bool _isLoading = false;
  String? _errorMessage;

  // OTP & Resume Session State
  String? _verificationToken;
  bool _alreadyVerifiedSession = false;
  int _otpSecondsRemaining = 0;
  int _resendCooldownSeconds = 0;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    _detectExistingVerifiedSession();
  }

  void _detectExistingVerifiedSession() {
    try {
      final currentUser = FirebaseAuth.instance.currentUser;
      if (currentUser != null &&
          currentUser.email != null &&
          currentUser.email!.isNotEmpty) {
        _emailController.text = currentUser.email!;
        if ((currentUser.displayName ?? '').trim().isNotEmpty) {
          _adminNameController.text = currentUser.displayName!.trim();
        }
        if (currentUser.emailVerified) {
          _alreadyVerifiedSession = true;
        }
      }
    } catch (_) {
      // Safe no-op in isolated widget tests without FirebaseAuth platform mocks.
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _firmNameController.dispose();
    _adminNameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    for (final c in _otpControllers) {
      c.dispose();
    }
    for (final f in _otpFocusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  String _colorToHex(Color color) {
    return '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
  }

  String get _currentOtpCode =>
      _otpControllers.map((c) => c.text.trim()).join();

  void _clearOtpBoxes() {
    for (final c in _otpControllers) {
      c.clear();
    }
  }

  void _startOtpTimers({
    int expirySeconds = 600,
    int cooldownSeconds = 60,
  }) {
    _countdownTimer?.cancel();
    setState(() {
      _otpSecondsRemaining = expirySeconds;
      _resendCooldownSeconds = cooldownSeconds;
    });

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_otpSecondsRemaining <= 0 && _resendCooldownSeconds <= 0) {
        timer.cancel();
        return;
      }
      setState(() {
        if (_otpSecondsRemaining > 0) _otpSecondsRemaining--;
        if (_resendCooldownSeconds > 0) _resendCooldownSeconds--;
      });
    });
  }

  String _formatCountdown(int totalSeconds) {
    final mins = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  void _showColorPicker() {
    final tokens = context.pcTokens;
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: tokens.surface,
        title: Text(
          'Select Brand Color',
          style: TextStyle(color: tokens.textPrimary),
        ),
        content: SingleChildScrollView(
          child: ColorPicker(
            pickerColor: _selectedColor,
            onColorChanged: (color) => setState(() => _selectedColor = color),
            labelTypes: const [],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text(
              'Done',
              style: TextStyle(
                color: tokens.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Step 2 -> Step 3: Dispatch 6-digit OTP via Resend serverless endpoint
  Future<void> _sendVerificationOtp({bool isResend = false}) async {
    if (!isResend && !(_adminFormKey.currentState?.validate() ?? false)) {
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final sender =
          widget.onSendOtp ?? ApiService.instance.sendRegistrationOtp;
      final res = await sender(
        email: _emailController.text.trim().toLowerCase(),
        adminName: _adminNameController.text.trim(),
        firmName: _firmNameController.text.trim(),
        primaryColor: _colorToHex(_selectedColor),
      );

      if (!mounted) return;

      if (res['success'] == true) {
        _clearOtpBoxes();
        _verificationToken = null;
        _startOtpTimers(
          expirySeconds: (res['expiresInSeconds'] as num?)?.toInt() ?? 600,
          cooldownSeconds: (res['cooldownSeconds'] as num?)?.toInt() ?? 60,
        );
        setState(() {
          _currentStep = 2;
        });
        if (isResend) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('A fresh 6-digit verification code has been sent.'),
            ),
          );
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _otpFocusNodes.first.requestFocus();
        });
      } else {
        final retryAfter = (res['retryAfterSeconds'] as num?)?.toInt();
        if (retryAfter != null && retryAfter > 0) {
          setState(() => _resendCooldownSeconds = retryAfter);
        }
        setState(() {
          _errorMessage = res['error'] as String? ??
              'Could not send verification code. Please try again.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = 'Failed to send verification code: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // Step 3 -> Step 4: Verify 6-digit OTP
  Future<void> _verifyOtpCode() async {
    final otp = _currentOtpCode;
    if (otp.length != 6 || int.tryParse(otp) == null) {
      setState(() {
        _errorMessage = 'Please enter all 6 digits of your verification code.';
      });
      return;
    }

    if (_otpSecondsRemaining <= 0) {
      setState(() {
        _errorMessage =
            'Your verification code has expired. Tap Resend Code to get a new one.';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final verifier =
          widget.onVerifyOtp ?? ApiService.instance.verifyRegistrationOtp;
      final res = await verifier(
        email: _emailController.text.trim().toLowerCase(),
        otp: otp,
      );

      if (!mounted) return;

      if (res['success'] == true &&
          (res['verificationToken'] as String? ?? '').isNotEmpty) {
        _countdownTimer?.cancel();
        setState(() {
          _verificationToken = res['verificationToken'] as String;
          _currentStep = 3;
          _errorMessage = null;
        });
      } else {
        setState(() {
          _errorMessage = res['error'] as String? ??
              'Invalid verification code. Please check your inbox and try again.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = 'Verification error: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _handleOtpBoxChanged(int index, String rawValue) {
    final digitsOnly = rawValue.replaceAll(RegExp(r'\D'), '');

    // Handle multi-digit paste cleanly into all 6 boxes
    if (digitsOnly.length > 1) {
      final chars = digitsOnly.substring(0, digitsOnly.length.clamp(0, 6));
      for (int i = 0; i < 6; i++) {
        _otpControllers[i].text = i < chars.length ? chars[i] : '';
      }
      final nextIndex = (chars.length < 6) ? chars.length : 5;
      _otpFocusNodes[nextIndex].requestFocus();
      setState(() => _errorMessage = null);
      return;
    }

    if (digitsOnly.isEmpty) {
      _otpControllers[index].clear();
      setState(() {});
      return;
    }

    _otpControllers[index].text = digitsOnly[0];
    _otpControllers[index].selection =
        const TextSelection.collapsed(offset: 1);

    if (index < 5) {
      _otpFocusNodes[index + 1].requestFocus();
    } else {
      _otpFocusNodes[index].unfocus();
    }
    setState(() => _errorMessage = null);
  }

  // Step 4: Finalize atomic Auth + Firm + Channels creation
  Future<void> _finalizeFirmCreation() async {
    if (!_termsAccepted) {
      setState(() {
        _errorMessage = 'Please accept the Terms of Service to proceed.';
      });
      return;
    }

    if (!_alreadyVerifiedSession &&
        (_verificationToken == null || _verificationToken!.isEmpty)) {
      setState(() {
        _errorMessage =
            'Verification session missing. Please verify your email code again.';
        _currentStep = 2;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final completer = widget.onCompleteRegistration ??
          ApiService.instance.completeFirmRegistration;
      final res = await completer(
        email: _emailController.text.trim().toLowerCase(),
        adminName: _adminNameController.text.trim(),
        firmName: _firmNameController.text.trim(),
        primaryColor: _colorToHex(_selectedColor),
        themeId: _selectedThemeId,
        termsAccepted: _termsAccepted,
        password: _passwordController.text,
        verificationToken: _verificationToken,
        useCurrentAuthBearer: _alreadyVerifiedSession,
      );

      if (!mounted) return;

      if (res['success'] != true) {
        setState(() {
          _errorMessage = res['error'] as String? ??
              'Could not complete firm registration. Please try again.';
        });
        return;
      }

      final firmId = res['firmId'] as String? ?? '';
      final customToken = res['customToken'] as String?;

      if (customToken != null && customToken.isNotEmpty) {
        await FirebaseAuth.instance.signInWithCustomToken(customToken);
      }
      await FirebaseAuth.instance.currentUser?.getIdToken(true);

      if (!mounted) return;

      try {
        await legacy_provider.Provider.of<app_auth.AuthProvider>(
          context,
          listen: false,
        ).refreshUserProfile();
      } catch (_) {}

      if (firmId.isNotEmpty) {
        await ref.read(firmNotifierProvider.notifier).loadFirm(firmId);
      }

      if (mounted) {
        context.go('/admin/dashboard');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = 'Failed to create firm: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final activeAccent = PcTokens.readableAccentOnLight(_selectedColor);
    final isWebMode = kIsWeb || widget.forceWebLayout;

    // Guard against unauthorized mobile access
    if (!isWebMode) {
      return Scaffold(
        backgroundColor: tokens.canvas,
        appBar: AppBar(backgroundColor: Colors.transparent),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Container(
                padding: const EdgeInsets.all(32),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: tokens.border),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        color: tokens.primarySoft,
                        shape: BoxShape.circle,
                        border: Border.all(color: tokens.primaryBorder),
                      ),
                      child: Icon(
                        Icons.computer,
                        size: 32,
                        color: tokens.primary,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'Web Only Feature',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Corporate firm registration and admin setup are managed exclusively through the web portal.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: tokens.textSecondary,
                        fontSize: 14,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 24),
                    ElevatedButton(
                      onPressed: () => context.go('/welcome'),
                      child: const Text('Back to Welcome'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: tokens.canvas,
      appBar: AppBar(
        title: const Text('Register Corporate Firm'),
        centerTitle: true,
        backgroundColor: tokens.surface,
        shape: Border(bottom: BorderSide(color: tokens.border)),
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: tokens.textPrimary),
          onPressed: () => context.go('/sign-in'),
        ),
        actions: [
          if (_alreadyVerifiedSession)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: TextButton.icon(
                onPressed: () async {
                  await FirebaseAuth.instance.signOut();
                  if (!mounted) return;
                  setState(() {
                    _alreadyVerifiedSession = false;
                    _emailController.clear();
                    _adminNameController.clear();
                    _currentStep = 0;
                  });
                },
                icon: Icon(Icons.logout_rounded, size: 16, color: tokens.textSecondary),
                label: Text(
                  'Switch account',
                  style: TextStyle(color: tokens.textSecondary, fontSize: 12.5),
                ),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Container(
                padding: const EdgeInsets.all(32.0),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: tokens.border),
                  boxShadow: [
                    BoxShadow(
                      color: tokens.textPrimary.withValues(alpha: 0.04),
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildStepIndicator(tokens, activeAccent),
                    const SizedBox(height: 28),
                    if (_errorMessage != null) ...[
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: tokens.urgentBg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: tokens.urgentBorder),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              color: tokens.urgentText,
                              size: 18,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                _errorMessage!,
                                style: TextStyle(
                                  color: tokens.urgentText,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                    ],
                    if (_currentStep == 0)
                      _buildFirmDetailsStep(tokens, activeAccent),
                    if (_currentStep == 1)
                      _buildAdminAccountStep(tokens, activeAccent),
                    if (_currentStep == 2)
                      _buildOtpVerificationStep(tokens, activeAccent),
                    if (_currentStep == 3)
                      _buildTermsAndConfirmStep(tokens, activeAccent),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStepIndicator(PcTokens tokens, Color activeAccent) {
    const steps = [
      'Firm Details',
      'Admin Account',
      'Email Code',
      'Launch Firm',
    ];

    return Row(
      children: List.generate(steps.length * 2 - 1, (index) {
        if (index.isOdd) {
          final completedLine = index ~/ 2 < _currentStep;
          return Expanded(
            child: Divider(
              color: completedLine ? activeAccent : tokens.border,
              thickness: 2,
            ),
          );
        }
        final stepIndex = index ~/ 2;
        final isActive = stepIndex == _currentStep;
        final isDone = stepIndex < _currentStep;

        return Column(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isDone
                    ? activeAccent
                    : (isActive
                        ? activeAccent.withValues(alpha: 0.12)
                        : tokens.surfaceSubtle),
                border: Border.all(
                  color: (isActive || isDone)
                      ? activeAccent
                      : tokens.borderStrong,
                  width: 1.8,
                ),
              ),
              child: Center(
                child: isDone
                    ? Icon(
                        Icons.check,
                        size: 16,
                        color: PcTokens.contrastOn(activeAccent),
                      )
                    : Text(
                        '${stepIndex + 1}',
                        style: TextStyle(
                          color: isActive ? activeAccent : tokens.textMuted,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              steps[stepIndex],
              style: TextStyle(
                fontSize: 11,
                color: isActive ? tokens.textPrimary : tokens.textMuted,
                fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        );
      }),
    );
  }

  // ── STEP 1: FIRM DETAILS & HARMONY THEME ──────────────────────────────────
  Widget _buildFirmDetailsStep(PcTokens tokens, Color activeAccent) {
    return Form(
      key: _firmFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_alreadyVerifiedSession) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 18),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: tokens.infoSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: tokens.infoAccent.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.verified_user_outlined,
                    size: 18,
                    color: tokens.infoAccent,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Signed in as ${_emailController.text} (verified). Complete your firm details below.',
                      style: TextStyle(
                        color: tokens.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          Text(
            'Company Information',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Configure your company name, brand accent color, and admin theme style.',
            style: TextStyle(color: tokens.textSecondary, fontSize: 13.5),
          ),
          const SizedBox(height: 24),
          TextFormField(
            key: const Key('register_firm_name_field'),
            controller: _firmNameController,
            maxLength: 100,
            style: TextStyle(color: tokens.textPrimary),
            decoration: InputDecoration(
              labelText: 'Company / Firm Name',
              hintText: 'e.g. Acme Corporation',
              counterText: '',
              prefixIcon: Icon(
                Icons.business_outlined,
                color: tokens.textMuted,
              ),
            ),
            validator: (v) {
              final clean = (v ?? '').trim();
              if (clean.isEmpty) return 'Please enter your firm name';
              if (clean.length < 2) {
                return 'Firm name must be at least 2 characters';
              }
              return null;
            },
          ),
          if (_alreadyVerifiedSession) ...[
            const SizedBox(height: 16),
            TextFormField(
              controller: _adminNameController,
              maxLength: 80,
              style: TextStyle(color: tokens.textPrimary),
              decoration: InputDecoration(
                labelText: 'Your Full Name',
                counterText: '',
                prefixIcon: Icon(Icons.person_outline, color: tokens.textMuted),
              ),
              validator: (v) {
                final clean = (v ?? '').trim();
                if (clean.length < 2) return 'Please enter your full name';
                return null;
              },
            ),
          ],
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tokens.border),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Brand Accent Color',
                        style: TextStyle(
                          color: tokens.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _colorToHex(_selectedColor),
                        style: TextStyle(
                          color: tokens.textSecondary,
                          fontSize: 12,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ),
                ),
                InkWell(
                  onTap: _showColorPicker,
                  borderRadius: BorderRadius.circular(24),
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: _selectedColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: tokens.borderStrong, width: 2),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'Admin Console Harmony Theme',
            style: TextStyle(
              color: tokens.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _themeOptions.map((opt) {
              final selected = _selectedThemeId == opt.id;
              return ChoiceChip(
                selected: selected,
                selectedColor: activeAccent.withValues(alpha: 0.14),
                backgroundColor: tokens.surfaceSubtle,
                side: BorderSide(
                  color: selected ? activeAccent : tokens.border,
                  width: selected ? 1.5 : 1,
                ),
                label: Text(
                  '${opt.label} · ${opt.subtitle}',
                  style: TextStyle(
                    color: selected ? activeAccent : tokens.textSecondary,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    fontSize: 12,
                  ),
                ),
                onSelected: (_) => setState(() => _selectedThemeId = opt.id),
              );
            }).toList(),
          ),
          const SizedBox(height: 30),
          ElevatedButton(
            key: const Key('register_step1_next_button'),
            onPressed: () {
              if (_firmFormKey.currentState!.validate()) {
                setState(() {
                  _errorMessage = null;
                  _currentStep = _alreadyVerifiedSession ? 3 : 1;
                });
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: activeAccent,
              foregroundColor: PcTokens.contrastOn(activeAccent),
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(
              _alreadyVerifiedSession
                  ? 'Next: Review & Launch'
                  : 'Next: Admin Account',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  // ── STEP 2: ADMIN ACCOUNT (COLLECT & DISPATCH OTP) ────────────────────────
  Widget _buildAdminAccountStep(PcTokens tokens, Color activeAccent) {
    return Form(
      key: _adminFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Administrator Details',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'We will send a 6-digit verification code to your corporate email before creating your account.',
            style: TextStyle(color: tokens.textSecondary, fontSize: 13.5),
          ),
          const SizedBox(height: 24),
          TextFormField(
            key: const Key('register_admin_name_field'),
            controller: _adminNameController,
            maxLength: 80,
            style: TextStyle(color: tokens.textPrimary),
            decoration: InputDecoration(
              labelText: 'Your Full Name',
              counterText: '',
              prefixIcon: Icon(Icons.person_outline, color: tokens.textMuted),
            ),
            validator: (v) {
              final clean = (v ?? '').trim();
              if (clean.isEmpty) return 'Please enter your name';
              if (clean.length < 2) return 'Name must be at least 2 characters';
              return null;
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('register_email_field'),
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            style: TextStyle(color: tokens.textPrimary),
            decoration: InputDecoration(
              labelText: 'Corporate Email',
              hintText: 'admin@company.com',
              prefixIcon: Icon(Icons.email_outlined, color: tokens.textMuted),
            ),
            validator: RegisterFirmPage.validateCorporateEmail,
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('register_password_field'),
            controller: _passwordController,
            obscureText: _obscurePassword,
            style: TextStyle(color: tokens.textPrimary),
            decoration: InputDecoration(
              labelText: 'Password',
              hintText: 'Minimum 8 characters',
              prefixIcon: Icon(Icons.lock_outline, color: tokens.textMuted),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscurePassword
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  color: tokens.textMuted,
                ),
                onPressed: () =>
                    setState(() => _obscurePassword = !_obscurePassword),
              ),
            ),
            validator: (v) => (v == null || v.length < 8)
                ? 'Password must be at least 8 characters'
                : null,
          ),
          const SizedBox(height: 30),
          Row(
            children: [
              OutlinedButton(
                onPressed: _isLoading
                    ? null
                    : () => setState(() {
                          _errorMessage = null;
                          _currentStep = 0;
                        }),
                style: OutlinedButton.styleFrom(
                  foregroundColor: tokens.textPrimary,
                  side: BorderSide(color: tokens.borderStrong),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 16,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('Back'),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: ElevatedButton(
                  key: const Key('register_send_otp_button'),
                  onPressed: _isLoading ? null : () => _sendVerificationOtp(),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: activeAccent,
                    foregroundColor: PcTokens.contrastOn(activeAccent),
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _isLoading
                      ? SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            color: PcTokens.contrastOn(activeAccent),
                            strokeWidth: 2,
                          ),
                        )
                      : const Text(
                          'Send 6-Digit Code',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── STEP 3: 2D ILLUSTRATION + 6-DIGIT EMAIL OTP ───────────────────────────
  Widget _buildOtpVerificationStep(PcTokens tokens, Color activeAccent) {
    final otpComplete = _currentOtpCode.length == 6;
    final firmTitle = _firmNameController.text.trim().isNotEmpty
        ? _firmNameController.text.trim()
        : 'Your Workspace';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Bespoke 2D Editorial Illustration Card with Firm Accent Frame
        Container(
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: activeAccent.withValues(alpha: 0.30),
              width: 1.5,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              AspectRatio(
                aspectRatio: 960 / 412,
                child: Image.asset(
                  'assets/images/otp_banner_2d.png',
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Container(
                    color: tokens.surfaceSubtle,
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.verified_user_rounded,
                      size: 54,
                      color: activeAccent,
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 12,
                right: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.surface.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: activeAccent.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: activeAccent,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 180),
                        child: Text(
                          firmTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.textPrimary,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text(
          'Enter Your 6-Digit Verification Code',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: tokens.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'We sent a one-time code to ${_emailController.text.trim().toLowerCase()}. Enter or paste the 6 digits below.',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: tokens.textSecondary,
            fontSize: 13.5,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 22),

        // 6-Cell OTP Input Row
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(6, (index) {
            return SizedBox(
              width: 56,
              child: KeyboardListener(
                focusNode: FocusNode(skipTraversal: true),
                onKeyEvent: (event) {
                  if (event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.backspace &&
                      _otpControllers[index].text.isEmpty &&
                      index > 0) {
                    _otpControllers[index - 1].clear();
                    _otpFocusNodes[index - 1].requestFocus();
                    setState(() {});
                  }
                },
                child: TextField(
                  key: Key('otp_digit_$index'),
                  controller: _otpControllers[index],
                  focusNode: _otpFocusNodes[index],
                  keyboardType: TextInputType.number,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: tokens.textPrimary,
                    fontFamily: 'monospace',
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                  ],
                  decoration: InputDecoration(
                    contentPadding: const EdgeInsets.symmetric(vertical: 14),
                    filled: true,
                    fillColor: tokens.surfaceSubtle,
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: _otpControllers[index].text.isNotEmpty
                            ? activeAccent
                            : tokens.borderStrong,
                        width:
                            _otpControllers[index].text.isNotEmpty ? 1.6 : 1.0,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: activeAccent, width: 2.0),
                    ),
                  ),
                  onChanged: (val) => _handleOtpBoxChanged(index, val),
                  onSubmitted: (_) {
                    if (_currentOtpCode.length == 6 && !_isLoading) {
                      _verifyOtpCode();
                    }
                  },
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 16),

        // Live Expiry Indicator
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: _otpSecondsRemaining > 0
                  ? tokens.surfaceSubtle
                  : tokens.urgentBg,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: _otpSecondsRemaining > 0
                    ? tokens.border
                    : tokens.urgentBorder,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.timer_outlined,
                  size: 14,
                  color: _otpSecondsRemaining > 0
                      ? tokens.textSecondary
                      : tokens.urgentText,
                ),
                const SizedBox(width: 6),
                Text(
                  _otpSecondsRemaining > 0
                      ? 'Code expires in ${_formatCountdown(_otpSecondsRemaining)}'
                      : 'Code expired — request a new code below',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _otpSecondsRemaining > 0
                        ? tokens.textSecondary
                        : tokens.urgentText,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),

        ElevatedButton(
          key: const Key('register_verify_otp_button'),
          onPressed: (_isLoading || !otpComplete) ? null : _verifyOtpCode,
          style: ElevatedButton.styleFrom(
            backgroundColor: activeAccent,
            foregroundColor: PcTokens.contrastOn(activeAccent),
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: _isLoading
              ? SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    color: PcTokens.contrastOn(activeAccent),
                    strokeWidth: 2,
                  ),
                )
              : const Text(
                  'Verify Code & Continue',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
        ),
        const SizedBox(height: 12),

        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed: _isLoading
                  ? null
                  : () {
                      _countdownTimer?.cancel();
                      setState(() {
                        _errorMessage = null;
                        _currentStep = 1;
                      });
                    },
              icon: Icon(
                Icons.edit_outlined,
                size: 15,
                color: tokens.textSecondary,
              ),
              label: Text(
                'Change email',
                style: TextStyle(color: tokens.textSecondary, fontSize: 13),
              ),
            ),
            TextButton(
              key: const Key('register_resend_otp_button'),
              onPressed: (_isLoading || _resendCooldownSeconds > 0)
                  ? null
                  : () => _sendVerificationOtp(isResend: true),
              child: Text(
                _resendCooldownSeconds > 0
                    ? 'Resend code in ${_resendCooldownSeconds}s'
                    : 'Resend Code',
                style: TextStyle(
                  color: _resendCooldownSeconds > 0
                      ? tokens.textMuted
                      : activeAccent,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── STEP 4: TERMS & ATOMIC WORKSPACE CREATION ─────────────────────────────
  Widget _buildTermsAndConfirmStep(PcTokens tokens, Color activeAccent) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Terms of Service & Plan',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: tokens.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tokens.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.infoSoft,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'PLAN: TRIAL TIER',
                      style: TextStyle(
                        color: tokens.infoAccent,
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '5 Team Seats Included',
                    style: TextStyle(
                      color: tokens.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '• Instant workspace provisioning with #general and #all-staff channels\n'
                '• Maximum 5 team seats during initial trial period\n'
                '• Tenant-isolated security rules & role-based access control\n'
                '• Upgrade or adjust branding anytime from the Admin Console',
                style: TextStyle(
                  color: tokens.textSecondary,
                  fontSize: 12.5,
                  height: 1.6,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Verified email confirmation badge (token-driven, truthful)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: tokens.online.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: tokens.online.withValues(alpha: 0.30)),
          ),
          child: Row(
            children: [
              Icon(Icons.verified_rounded, color: tokens.online, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Verified administrator email: ${_emailController.text.trim().toLowerCase()}',
                  style: TextStyle(
                    color: tokens.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        Material(
          color: Colors.transparent,
          child: CheckboxListTile(
            key: const Key('register_terms_checkbox'),
            value: _termsAccepted,
            onChanged: (val) => setState(() => _termsAccepted = val ?? false),
            activeColor: activeAccent,
            contentPadding: EdgeInsets.zero,
            title: Text(
              'I accept the ProntoChat Master Services Agreement and Workspace Terms of Service.',
              style: TextStyle(color: tokens.textPrimary, fontSize: 13),
            ),
          ),
        ),
        const SizedBox(height: 20),
        ElevatedButton(
          key: const Key('register_complete_button'),
          onPressed:
              (_isLoading || !_termsAccepted) ? null : _finalizeFirmCreation,
          style: ElevatedButton.styleFrom(
            backgroundColor: activeAccent,
            foregroundColor: PcTokens.contrastOn(activeAccent),
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: _isLoading
              ? SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    color: PcTokens.contrastOn(activeAccent),
                    strokeWidth: 2,
                  ),
                )
              : const Text(
                  'Complete Registration & Open Console',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                ),
        ),
      ],
    );
  }
}
