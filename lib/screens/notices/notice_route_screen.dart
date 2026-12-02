import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:provider/provider.dart' as provider;
import '../../models/membership.dart';
import '../../models/notice_model.dart';
import '../../providers/auth_provider.dart';
import '../../providers/firm/providers.dart';
import '../../services/db_service.dart';
import '../../services/notices_service.dart';
import '../../theme/pc_tokens.dart';
import 'notice_detail_screen.dart';

/// Direct/deep-link entry point for opening a single notice by ID.
/// Enforces audience visibility and shows a generic "Not available" view
/// without leaking any notice metadata when outside the user's audience.
class NoticeRouteScreen extends ConsumerStatefulWidget {
  final String noticeId;
  final String? firmId;

  const NoticeRouteScreen({
    super.key,
    required this.noticeId,
    this.firmId,
  });

  @override
  ConsumerState<NoticeRouteScreen> createState() => _NoticeRouteScreenState();
}

class _NoticeRouteScreenState extends ConsumerState<NoticeRouteScreen> {
  bool _isLoading = true;
  NoticeModel? _notice;
  String? _resolvedFirmId;
  String? _departmentId;
  String _role = 'employee';
  bool _resolved = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_resolved) {
      _resolved = true;
      _loadNotice();
    }
  }

  Future<void> _loadNotice() async {
    final auth = provider.Provider.of<AuthProvider>(context, listen: false);
    final uid = auth.currentUserId;
    final activeFirm = ref.read(currentFirmProvider);
    final memberDoc = ref.read(myMembershipStreamProvider).value;
    final firmId = widget.firmId?.isNotEmpty == true
        ? widget.firmId!
        : (activeFirm?.firmId ??
            (memberDoc?.data()?['firmId'] as String?) ??
            '');

    if (uid == null || uid.isEmpty || firmId.isEmpty) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }

    String? deptId;
    String role = 'employee';
    try {
      final firmMemberDoc =
          await DBService.instance.streamMember(firmId, uid).first;
      if (firmMemberDoc.exists) {
        final m = Membership.fromFirestore(firmMemberDoc);
        deptId = m.departmentId;
        role = m.role.name;
      }
    } catch (_) {}

    final isAdminOrLead =
        role == 'admin' || role == 'super_admin' || role == 'lead';

    final notice = await NoticesService.instance.fetchNoticeForViewer(
      firmId: firmId,
      noticeId: widget.noticeId,
      uid: uid,
      departmentId: deptId,
      isAdminOrLead: isAdminOrLead,
    );

    if (mounted) {
      setState(() {
        _resolvedFirmId = firmId;
        _departmentId = deptId;
        _role = role;
        _notice = notice;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final auth = provider.Provider.of<AuthProvider>(context, listen: false);
    final activeFirm = ref.watch(currentFirmProvider);

    if (_isLoading) {
      return Scaffold(
        backgroundColor: tokens.canvas,
        appBar: AppBar(
          backgroundColor: tokens.surface,
          elevation: 0,
        ),
        body: Center(
          child: CircularProgressIndicator(color: tokens.primary),
        ),
      );
    }

    if (_notice == null) {
      return Scaffold(
        backgroundColor: tokens.canvas,
        appBar: AppBar(
          backgroundColor: tokens.surface,
          elevation: 0,
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(height: 1, color: tokens.border),
          ),
          title: Text(
            'Notice',
            style: TextStyle(
              color: tokens.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Not available',
              style: TextStyle(
                color: tokens.textSecondary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      );
    }

    return NoticeDetailScreen(
      notice: _notice!,
      firm: activeFirm?.firmId == _resolvedFirmId ? activeFirm : null,
      firmId: _resolvedFirmId,
      currentUid: auth.currentUserId ?? '',
      currentUserName: auth.currentUserName,
      currentUserRole: _role,
      userDepartmentId: _departmentId,
    );
  }
}
