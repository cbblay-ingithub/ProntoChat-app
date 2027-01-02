import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Service class for interacting with Vercel serverless API endpoints
/// replacing any reliance on paid Firebase Cloud Functions.
class ApiService {
  ApiService._internal();
  static final ApiService instance = ApiService._internal();

  /// Default Vercel bridge base URL (can be overridden via `--dart-define=API_BASE_URL=...`)
  static String baseUrl = const String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://bridge-sigma-plum.vercel.app/api',
  );

  /// Configure custom API base URL
  static void setBaseUrl(String url) {
    baseUrl = url.endsWith('/') ? url.substring(0, url.length - 1) : url;
  }

  Future<Map<String, String>> _jsonHeaders({bool includeAuth = false}) async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (includeAuth) {
      final user = FirebaseAuth.instance.currentUser;
      if (user != null) {
        final token = await user.getIdToken();
        if (token != null && token.isNotEmpty) {
          headers['Authorization'] = 'Bearer $token';
        }
      }
    }
    return headers;
  }

  Map<String, dynamic> _decodeResponse(http.Response response) {
    Map<String, dynamic> decoded = const {};
    try {
      final raw = jsonDecode(response.body);
      if (raw is Map<String, dynamic>) {
        decoded = raw;
      }
    } catch (_) {}

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded.isNotEmpty ? decoded : {'success': true};
    }

    return {
      'success': false,
      'statusCode': response.statusCode,
      'error': decoded['error'] as String? ??
          'Server error (HTTP ${response.statusCode})',
      if (decoded['retryAfterSeconds'] != null)
        'retryAfterSeconds': decoded['retryAfterSeconds'],
      if (decoded['remainingAttempts'] != null)
        'remainingAttempts': decoded['remainingAttempts'],
    };
  }

  /// Check serverless endpoint health & Spark Plan compatibility mode
  Future<Map<String, dynamic>?> checkHealth() async {
    try {
      final uri = Uri.parse('$baseUrl/health');
      final response = await http.get(uri).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      } else {
        debugPrint(
          '[ApiService] Health check returned HTTP ${response.statusCode}',
        );
        return null;
      }
    } catch (e) {
      debugPrint('[ApiService] Health check exception: $e');
      return null;
    }
  }

  /// Request a 6-digit registration OTP sent via Resend branded HTML email
  Future<Map<String, dynamic>> sendRegistrationOtp({
    required String email,
    required String adminName,
    required String firmName,
    required String primaryColor,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/register-firm');
      final response = await http
          .post(
            uri,
            headers: await _jsonHeaders(),
            body: jsonEncode({
              'action': 'sendOtp',
              'email': email.trim(),
              'adminName': adminName.trim(),
              'firmName': firmName.trim(),
              'primaryColor': primaryColor,
            }),
          )
          .timeout(const Duration(seconds: 20));
      return _decodeResponse(response);
    } catch (e) {
      debugPrint('[ApiService] sendRegistrationOtp exception: $e');
      return {
        'success': false,
        'error':
            'Could not reach verification server. Check your connection and try again.',
      };
    }
  }

  /// Verify the 6-digit OTP and obtain a short-lived HMAC verificationToken
  Future<Map<String, dynamic>> verifyRegistrationOtp({
    required String email,
    required String otp,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/register-firm');
      final response = await http
          .post(
            uri,
            headers: await _jsonHeaders(),
            body: jsonEncode({
              'action': 'verifyOtp',
              'email': email.trim(),
              'otp': otp.trim(),
            }),
          )
          .timeout(const Duration(seconds: 15));
      return _decodeResponse(response);
    } catch (e) {
      debugPrint('[ApiService] verifyRegistrationOtp exception: $e');
      return {
        'success': false,
        'error':
            'Could not verify code due to a network error. Please try again.',
      };
    }
  }

  /// Provision the verified admin Auth user + Firm + Memberships + Default Channels atomically
  Future<Map<String, dynamic>> completeFirmRegistration({
    required String email,
    required String adminName,
    required String firmName,
    required String primaryColor,
    required String themeId,
    required bool termsAccepted,
    String? password,
    String? verificationToken,
    bool useCurrentAuthBearer = false,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/register-firm');
      final response = await http
          .post(
            uri,
            headers: await _jsonHeaders(includeAuth: useCurrentAuthBearer),
            body: jsonEncode({
              'action': 'completeRegistration',
              'email': email.trim(),
              'adminName': adminName.trim(),
              'firmName': firmName.trim(),
              'primaryColor': primaryColor,
              'themeId': themeId,
              'termsAccepted': termsAccepted,
              if (password != null && password.isNotEmpty) 'password': password,
              if (verificationToken != null && verificationToken.isNotEmpty)
                'verificationToken': verificationToken,
            }),
          )
          .timeout(const Duration(seconds: 25));
      return _decodeResponse(response);
    } catch (e) {
      debugPrint('[ApiService] completeFirmRegistration exception: $e');
      return {
        'success': false,
        'error':
            'Could not complete workspace registration. Check your connection and try again.',
      };
    }
  }

  /// Verify employee pre-approval status via Vercel serverless function
  Future<Map<String, dynamic>> checkPreApproval({
    required String firmId,
    required String email,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/onboard');
      final response = await http
          .post(
            uri,
            headers: await _jsonHeaders(),
            body: jsonEncode({
              'firmId': firmId,
              'email': email,
              'action': 'check',
            }),
          )
          .timeout(const Duration(seconds: 15));
      return _decodeResponse(response);
    } catch (e) {
      debugPrint('[ApiService] Pre-approval check exception: $e');
      return {'success': false, 'error': e.toString()};
    }
  }

  /// Claim pre-approved membership via Vercel serverless function
  Future<Map<String, dynamic>> claimMembership({
    required String firmId,
    required String email,
    required String uid,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/onboard');
      final response = await http
          .post(
            uri,
            headers: await _jsonHeaders(includeAuth: true),
            body: jsonEncode({
              'firmId': firmId,
              'email': email,
              'uid': uid,
              'action': 'claim',
            }),
          )
          .timeout(const Duration(seconds: 15));
      return _decodeResponse(response);
    } catch (e) {
      debugPrint('[ApiService] Claim membership exception: $e');
      return {'success': false, 'error': e.toString()};
    }
  }

  /// Perform administrative server action via Vercel serverless endpoint
  Future<Map<String, dynamic>> performAdminAction({
    required String action,
    required String firmId,
    String? targetUid,
    String? status,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/admin');
      final response = await http
          .post(
            uri,
            headers: await _jsonHeaders(includeAuth: action != 'verifyFirm'),
            body: jsonEncode({
              'action': action,
              'firmId': firmId,
              'targetUid': ?targetUid,
              'status': ?status,
            }),
          )
          .timeout(const Duration(seconds: 15));
      return _decodeResponse(response);
    } catch (e) {
      debugPrint('[ApiService] Perform admin action exception: $e');
      return {'success': false, 'error': e.toString()};
    }
  }

  /// Generate a Project Group report (minutes or progress) via Vercel + Gemini
  Future<Map<String, dynamic>> generateProjectReport({
    required String firmId,
    required String conversationId,
    required String mode, // 'minutes' | 'progress'
    required DateTime dateFrom,
    required DateTime dateTo,
    String? projectName,
    bool includePreviousReport = true,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/generate-project-report');
      final response = await http
          .post(
            uri,
            headers: await _jsonHeaders(includeAuth: true),
            body: jsonEncode({
              'firmId': firmId,
              'conversationId': conversationId,
              'mode': mode,
              'dateFrom': dateFrom.toUtc().toIso8601String(),
              'dateTo': dateTo.toUtc().toIso8601String(),
              'projectName': ?projectName,
              'includePreviousReport': includePreviousReport,
            }),
          )
          .timeout(const Duration(seconds: 30));
      return _decodeResponse(response);
    } catch (e) {
      debugPrint('[ApiService] Generate project report exception: $e');
      return {'success': false, 'error': e.toString()};
    }
  }
}
