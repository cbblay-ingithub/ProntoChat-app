import 'package:cloud_firestore/cloud_firestore.dart';
import 'media_ref.dart';

/// Represents a firm/organization in the ProntoChat system.
/// Firms are the top-level multi-tenant entity that groups employees and admins.
class Firm {
  /// Firestore document ID
  final String firmId;

  /// Display name of the firm (e.g., "Acme Corporation")
  final String name;

  /// Primary brand color as hex string (e.g., "#295CB4")
  final String primaryColor;

  /// Harmony theme identifier for Admin Web ("calm" | "harmony" | "contrast" | "balanced" | "playful")
  final String themeId;

  /// UID of the admin/owner who created this firm
  final String ownerUid;

  /// Backward-compatible alias for ownerUid
  String get adminId => ownerUid;

  /// Plan name (fixed "trial" default)
  final String plan;

  /// Status of the firm ("active" | "suspended")
  final String status;

  /// Seat limit for the firm (fixed 5 for trial)
  final int seatLimit;

  /// Current seat usage counter (includes admin + staff)
  final int seatCount;

  /// Timestamp when terms of service were accepted
  final DateTime termsAcceptedAt;

  /// Timestamp when the firm was created
  final DateTime createdAt;

  /// Optional secondary brand color for UI accents
  final String? secondaryColor;

  /// Optional logo URL for brand styling
  final String? logoUrl;

  /// Optional media reference for brand logo (Cloudinary)
  final MediaRef? logo;

  /// Optional invite token
  final String? inviteToken;

  /// Privacy settings
  final bool showLastSeen;
  final bool showReadReceipts;

  /// Notice settings
  final bool leadsMayTargetBeyondOwnDepartment;

  /// Optional welcome text displayed on the join screen
  final String? welcomeText;

  static const int defaultTrialSeatLimit = 20;

  Firm({
    required this.firmId,
    required this.name,
    required this.primaryColor,
    this.themeId = 'calm',
    String? ownerUid,
    String? adminId,
    this.plan = 'trial',
    this.status = 'active',
    this.seatLimit = defaultTrialSeatLimit,
    this.seatCount = 1,
    DateTime? termsAcceptedAt,
    DateTime? createdAt,
    this.secondaryColor,
    this.logoUrl,
    this.logo,
    this.inviteToken,
    this.showLastSeen = true,
    this.showReadReceipts = true,
    this.leadsMayTargetBeyondOwnDepartment = true,
    this.welcomeText,
  })  : ownerUid = ownerUid ?? adminId ?? '',
        createdAt = createdAt ?? DateTime.now(),
        termsAcceptedAt = termsAcceptedAt ?? createdAt ?? DateTime.now();

  bool get isSuspended => status == 'suspended';
  bool get isActive => status == 'active';

  Firm copyWith({
    String? firmId,
    String? name,
    String? primaryColor,
    String? themeId,
    String? ownerUid,
    String? plan,
    String? status,
    int? seatLimit,
    int? seatCount,
    DateTime? termsAcceptedAt,
    DateTime? createdAt,
    String? secondaryColor,
    String? logoUrl,
    MediaRef? logo,
    String? inviteToken,
    bool? showLastSeen,
    bool? showReadReceipts,
    bool? leadsMayTargetBeyondOwnDepartment,
    String? welcomeText,
  }) {
    return Firm(
      firmId: firmId ?? this.firmId,
      name: name ?? this.name,
      primaryColor: primaryColor ?? this.primaryColor,
      themeId: themeId ?? this.themeId,
      ownerUid: ownerUid ?? this.ownerUid,
      plan: plan ?? this.plan,
      status: status ?? this.status,
      seatLimit: seatLimit ?? this.seatLimit,
      seatCount: seatCount ?? this.seatCount,
      termsAcceptedAt: termsAcceptedAt ?? this.termsAcceptedAt,
      createdAt: createdAt ?? this.createdAt,
      secondaryColor: secondaryColor ?? this.secondaryColor,
      logoUrl: logoUrl ?? this.logoUrl,
      logo: logo ?? this.logo,
      inviteToken: inviteToken ?? this.inviteToken,
      showLastSeen: showLastSeen ?? this.showLastSeen,
      showReadReceipts: showReadReceipts ?? this.showReadReceipts,
      leadsMayTargetBeyondOwnDepartment:
          leadsMayTargetBeyondOwnDepartment ??
              this.leadsMayTargetBeyondOwnDepartment,
      welcomeText: welcomeText ?? this.welcomeText,
    );
  }

  factory Firm.fromJson(Map<String, dynamic> json) {
    MediaRef? parsedLogo;
    if (json['logo'] is Map) {
      parsedLogo =
          MediaRef.fromMap(Map<String, dynamic>.from(json['logo'] as Map));
    }

    final noticesMap = json['notices'] is Map
        ? (json['notices'] as Map<String, dynamic>)
        : null;
    final leadsMayTarget = noticesMap != null &&
            noticesMap.containsKey('leadsMayTargetBeyondOwnDepartment')
        ? (noticesMap['leadsMayTargetBeyondOwnDepartment'] as bool? ?? true)
        : true;

    return Firm(
      firmId: json['firmId'] as String? ?? '',
      name: json['name'] as String? ?? '',
      primaryColor: json['primaryColor'] as String? ?? '#295CB4',
      themeId: json['themeId'] as String? ?? 'calm',
      ownerUid: (json['ownerUid'] ?? json['adminId']) as String? ?? '',
      plan: json['plan'] as String? ?? 'trial',
      status: json['status'] as String? ?? 'active',
      seatLimit: (json['seatLimit'] as num?)?.toInt() ?? defaultTrialSeatLimit,
      seatCount: (json['seatCount'] as num?)?.toInt() ?? 1,
      termsAcceptedAt: json['termsAcceptedAt'] != null
          ? DateTime.tryParse(json['termsAcceptedAt'].toString()) ??
              DateTime.now()
          : DateTime.now(),
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString()) ?? DateTime.now()
          : DateTime.now(),
      secondaryColor: json['secondaryColor'] as String?,
      logoUrl: json['logoUrl'] as String?,
      logo: parsedLogo,
      inviteToken: json['inviteToken'] as String?,
      showLastSeen: json['showLastSeen'] as bool? ?? true,
      showReadReceipts: json['showReadReceipts'] as bool? ?? true,
      leadsMayTargetBeyondOwnDepartment: leadsMayTarget,
      welcomeText: json['welcomeText'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'firmId': firmId,
      'name': name,
      'primaryColor': primaryColor,
      'themeId': themeId,
      'ownerUid': ownerUid,
      'adminId': ownerUid,
      'plan': plan,
      'status': status,
      'seatLimit': seatLimit,
      'seatCount': seatCount,
      'termsAcceptedAt': termsAcceptedAt.toIso8601String(),
      'createdAt': createdAt.toIso8601String(),
      if (secondaryColor != null) 'secondaryColor': secondaryColor,
      if (logoUrl != null) 'logoUrl': logoUrl,
      if (logo != null) 'logo': logo!.toMap(),
      if (inviteToken != null) 'inviteToken': inviteToken,
      if (welcomeText != null) 'welcomeText': welcomeText,
      'showLastSeen': showLastSeen,
      'showReadReceipts': showReadReceipts,
      'notices': {
        'leadsMayTargetBeyondOwnDepartment': leadsMayTargetBeyondOwnDepartment,
      },
    };
  }

  factory Firm.fromFirestore(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? {};

    DateTime parseDate(dynamic val) {
      if (val is Timestamp) return val.toDate();
      if (val is String) return DateTime.tryParse(val) ?? DateTime.now();
      return DateTime.now();
    }

    final createdAt = parseDate(data['createdAt']);
    final termsAcceptedAt = data['termsAcceptedAt'] != null
        ? parseDate(data['termsAcceptedAt'])
        : createdAt;

    MediaRef? parsedLogo;
    if (data['logo'] is Map) {
      parsedLogo =
          MediaRef.fromMap(Map<String, dynamic>.from(data['logo'] as Map));
    }

    final noticesMap = data['notices'] is Map
        ? (data['notices'] as Map<String, dynamic>)
        : null;
    final leadsMayTarget = noticesMap != null &&
            noticesMap.containsKey('leadsMayTargetBeyondOwnDepartment')
        ? (noticesMap['leadsMayTargetBeyondOwnDepartment'] as bool? ?? true)
        : true;

    final parsedPlan = data['plan'] as String? ?? 'trial';
    final rawSeatLimit =
        (data['seatLimit'] as num?)?.toInt() ?? defaultTrialSeatLimit;
    final effectiveSeatLimit =
        (parsedPlan == 'trial' && rawSeatLimit < defaultTrialSeatLimit)
            ? defaultTrialSeatLimit
            : rawSeatLimit;

    return Firm(
      firmId: doc.id,
      name: data['name'] as String? ?? '',
      primaryColor: data['primaryColor'] as String? ?? '#295CB4',
      themeId: data['themeId'] as String? ?? 'calm',
      ownerUid: (data['ownerUid'] ?? data['adminId']) as String? ?? '',
      plan: parsedPlan,
      status: data['status'] as String? ?? 'active',
      seatLimit: effectiveSeatLimit,
      seatCount: (data['seatCount'] as num?)?.toInt() ?? 1,
      termsAcceptedAt: termsAcceptedAt,
      createdAt: createdAt,
      secondaryColor: data['secondaryColor'] as String?,
      logoUrl: data['logoUrl'] as String?,
      logo: parsedLogo,
      inviteToken: data['inviteToken'] as String?,
      showLastSeen: data['showLastSeen'] as bool? ?? true,
      showReadReceipts: data['showReadReceipts'] as bool? ?? true,
      leadsMayTargetBeyondOwnDepartment: leadsMayTarget,
      welcomeText: data['welcomeText'] as String?,
    );
  }

  Map<String, dynamic> toFirestore() {
    return {
      'name': name,
      'primaryColor': primaryColor,
      'themeId': themeId,
      'ownerUid': ownerUid,
      'adminId': ownerUid,
      'plan': plan,
      'status': status,
      'seatLimit': seatLimit,
      'seatCount': seatCount,
      'termsAcceptedAt': Timestamp.fromDate(termsAcceptedAt),
      'createdAt': Timestamp.fromDate(createdAt),
      if (secondaryColor != null) 'secondaryColor': secondaryColor,
      if (logoUrl != null) 'logoUrl': logoUrl,
      if (logo != null) 'logo': logo!.toMap(),
      if (inviteToken != null) 'inviteToken': inviteToken,
      if (welcomeText != null) 'welcomeText': welcomeText,
      'showLastSeen': showLastSeen,
      'showReadReceipts': showReadReceipts,
      'notices': {
        'leadsMayTargetBeyondOwnDepartment': leadsMayTargetBeyondOwnDepartment,
      },
    };
  }
}

/// Extension methods for Firestore conversion compatibility
extension FirmFirestore on Firm {
  static Firm fromFirestore(DocumentSnapshot<Map<String, dynamic>> doc) {
    return Firm.fromFirestore(doc);
  }
}
