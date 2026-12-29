import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/providers/firm/firm_notifier.dart';
import 'package:pronto_chat/providers/firm/firm_state.dart';
import 'package:pronto_chat/services/db_service.dart';
import 'package:pronto_chat/theme/pc_tokens.dart';

/// Provider for DBService singleton
final dbServiceProvider = Provider<DBService>((ref) {
  return DBService.instance;
});

/// Provider for FirmNotifier StateNotifier
final firmNotifierProvider = StateNotifierProvider<FirmNotifier, FirmState>((
  ref,
) {
  final dbService = ref.watch(dbServiceProvider);
  return FirmNotifier(dbService: dbService);
});

/// Convenience provider to get the current firm
final currentFirmProvider = Provider<Firm?>((ref) {
  final firmState = ref.watch(firmNotifierProvider);
  return firmState.currentFirm;
});

/// Convenience provider to check if a firm operation is loading
final isFirmLoadingProvider = Provider<bool>((ref) {
  final firmState = ref.watch(firmNotifierProvider);
  return firmState.isLoading;
});

/// Convenience provider to get any firm-related errors
final firmErrorProvider = Provider<String?>((ref) {
  final firmState = ref.watch(firmNotifierProvider);
  return firmState.error;
});

/// Convenience provider to get all user firms
final userFirmsProvider = Provider<List<Firm>>((ref) {
  final firmState = ref.watch(firmNotifierProvider);
  return firmState.userFirms;
});

// Helper to convert hex color string to Color object
Color hexToColor(String hexString, Color fallback) {
  try {
    String colorString = hexString.toUpperCase().replaceAll('#', '');
    if (colorString.length == 6) {
      colorString = 'FF$colorString';
    }
    if (colorString.length == 8) {
      final value = int.tryParse(colorString, radix: 16);
      if (value != null) {
        return Color(value);
      }
    }
  } catch (e) {
    debugPrint('Error parsing color $hexString: $e');
  }
  return fallback;
}

/// Provider for Firebase Auth state stream
final firebaseUserProvider = StreamProvider<User?>((ref) {
  return FirebaseAuth.instance.authStateChanges();
});

/// Stream of the current user's membership document
final myMembershipStreamProvider = StreamProvider<DocumentSnapshot<Map<String, dynamic>>?>((ref) {
  final uid = ref.watch(
    firebaseUserProvider.select(
      (a) => a.valueOrNull?.uid ?? FirebaseAuth.instance.currentUser?.uid,
    ),
  );
  if (uid == null || uid.isEmpty) {
    return Stream.value(null);
  }
  
  final controller = StreamController<DocumentSnapshot<Map<String, dynamic>>?>();
  
  final sub = FirebaseFirestore.instance
      .collection('Memberships')
      .doc(uid)
      .snapshots()
      .listen((doc) async {
        if (doc.exists) {
          if (!controller.isClosed) controller.add(doc);
        } else {
          // If root membership doc does not exist, check user document for firmIds or ownedFirmId
          try {
            final userDoc = await FirebaseFirestore.instance
                .collection('Users')
                .doc(uid)
                .get();

            if (userDoc.exists) {
              final userData = userDoc.data() ?? {};
              final rawFirmIds = userData['firmIds'] as List<dynamic>?;
              final ownedFirmId = userData['ownedFirmId'] as String?;
              final firmId = (rawFirmIds != null && rawFirmIds.isNotEmpty)
                  ? rawFirmIds.first.toString()
                  : ownedFirmId;

              if (firmId != null && firmId.isNotEmpty) {
                final memberDoc = await FirebaseFirestore.instance
                    .collection('Firms')
                    .doc(firmId)
                    .collection('members')
                    .doc(uid)
                    .get();

                if (memberDoc.exists) {
                  final mData = memberDoc.data() ?? {};
                  final healedData = <String, dynamic>{
                    'uid': uid,
                    'firmId': firmId,
                    'status': mData['status'] ?? 'active',
                    'role': mData['role'] ?? 'employee',
                    'createdAt': mData['createdAt'] ?? FieldValue.serverTimestamp(),
                    'joinedAt': mData['joinedAt'] ?? FieldValue.serverTimestamp(),
                  };
                  if (mData['departmentId'] != null) {
                    healedData['departmentId'] = mData['departmentId'];
                  }
                  await FirebaseFirestore.instance
                      .collection('Memberships')
                      .doc(uid)
                      .set(healedData, SetOptions(merge: true));
                  return;
                }
              }

              // Fallback: check if they are adminId of any firm
              final firmsQuery = await FirebaseFirestore.instance
                  .collection('Firms')
                  .where('adminId', isEqualTo: uid)
                  .limit(1)
                  .get();

              if (firmsQuery.docs.isNotEmpty) {
                final fId = firmsQuery.docs.first.id;
                await FirebaseFirestore.instance
                    .collection('Memberships')
                    .doc(uid)
                    .set({
                  'uid': uid,
                  'firmId': fId,
                  'status': 'active',
                  'role': 'admin',
                  'createdAt': FieldValue.serverTimestamp(),
                  'joinedAt': FieldValue.serverTimestamp(),
                }, SetOptions(merge: true));
                return;
              }
            }
          } catch (e) {
            debugPrint('Error auto-resolving membership: $e');
          }
          if (!controller.isClosed) controller.add(doc);
        }
      }, onError: (error) {
        debugPrint('myMembershipStreamProvider error: $error');
        if (!controller.isClosed) {
          controller.addError(error);
        }
      });

  ref.onDispose(() {
    sub.cancel();
    controller.close();
  });
  
  return controller.stream;
});

/// Provider that reactively loads the firm document once membership is approved
final membershipLoaderProvider = Provider<void>((ref) {
  final membershipAsync = ref.watch(myMembershipStreamProvider);
  
  membershipAsync.whenData((doc) {
    if (doc != null && doc.exists) {
      final data = doc.data();
      if (data != null) {
        final status = data['status'] as String? ?? 'pending';
        final firmId = data['firmId'] as String? ?? '';
        
        if ((status == 'approved' || status == 'active') && firmId.isNotEmpty) {
          // Fetch the firm document once membership is approved
          Future.microtask(() {
            ref.read(firmNotifierProvider.notifier).loadFirm(firmId);
          });
        }
      }
    }
  });
});

/// Exposes a ThemeData object derived from the approved firm's colors.
/// Defaults to ProntoChat's Clean Light Mode + dynamic firm accent tokens.
final brandThemeProvider = Provider<ThemeData>((ref) {
  final currentFirm = ref.watch(currentFirmProvider);
  final membershipAsync = ref.watch(myMembershipStreamProvider);

  final membershipDoc = membershipAsync.value;
  final isApproved = membershipDoc != null &&
      membershipDoc.exists &&
      (membershipDoc.data()?['status'] == 'approved' ||
          membershipDoc.data()?['status'] == 'active');

  if (!isApproved || currentFirm == null) {
    return PcThemeBuilder.buildLightTheme();
  }

  final primaryColor = hexToColor(
    currentFirm.primaryColor,
    PcTokens.defaultBrandBlue,
  );
  final secondaryColor = currentFirm.secondaryColor != null
      ? hexToColor(currentFirm.secondaryColor!, primaryColor)
      : primaryColor;

  return PcThemeBuilder.buildLightTheme(
    primaryColor: primaryColor,
    secondaryColor: secondaryColor,
  );
});

/// Dark ThemeData matching the approved firm's accent for employee dark mode.
final brandDarkThemeProvider = Provider<ThemeData>((ref) {
  final currentFirm = ref.watch(currentFirmProvider);
  final membershipAsync = ref.watch(myMembershipStreamProvider);

  final membershipDoc = membershipAsync.value;
  final isApproved = membershipDoc != null &&
      membershipDoc.exists &&
      (membershipDoc.data()?['status'] == 'approved' ||
          membershipDoc.data()?['status'] == 'active');

  if (!isApproved || currentFirm == null) {
    return PcThemeBuilder.buildDarkTheme();
  }

  final primaryColor = hexToColor(
    currentFirm.primaryColor,
    PcTokens.defaultBrandBlue,
  );
  final secondaryColor = currentFirm.secondaryColor != null
      ? hexToColor(currentFirm.secondaryColor!, primaryColor)
      : primaryColor;

  return PcThemeBuilder.buildDarkTheme(
    primaryColor: primaryColor,
    secondaryColor: secondaryColor,
  );
});

/// Manages the employee user's Light/Dark ThemeMode with zero startup delay
/// and non-blocking Firestore persistence on `Users/{uid}.themeMode`.
class EmployeeThemeModeNotifier extends StateNotifier<ThemeMode> {
  EmployeeThemeModeNotifier() : super(ThemeMode.light);

  String? _loadedUid;

  Future<void> syncForUser(String? uid) async {
    if (uid == null || uid.isEmpty || uid == _loadedUid) return;
    _loadedUid = uid;
    try {
      final doc =
          await FirebaseFirestore.instance.collection('Users').doc(uid).get();
      if (!mounted) return;
      final saved = doc.data()?['themeMode'] as String?;
      if (saved == 'dark') {
        state = ThemeMode.dark;
      } else if (saved == 'light') {
        state = ThemeMode.light;
      }
    } catch (_) {
      // Keep default ThemeMode.light silently when offline or uninitialized.
    }
  }

  Future<void> setDarkMode(bool enabled, {String? uid}) async {
    final next = enabled ? ThemeMode.dark : ThemeMode.light;
    state = next;

    final targetUid = (uid != null && uid.isNotEmpty) ? uid : _loadedUid;
    if (targetUid != null && targetUid.isNotEmpty) {
      _loadedUid = targetUid;
      try {
        await FirebaseFirestore.instance
            .collection('Users')
            .doc(targetUid)
            .set({'themeMode': next.name}, SetOptions(merge: true));
      } catch (_) {}
    }
  }
}

final employeeThemeModeProvider =
    StateNotifierProvider<EmployeeThemeModeNotifier, ThemeMode>((ref) {
  return EmployeeThemeModeNotifier();
});

