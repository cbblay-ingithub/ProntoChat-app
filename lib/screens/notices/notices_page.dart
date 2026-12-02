import 'package:flutter/material.dart';
import '../../models/firm.dart';
import '../../theme/pc_tokens.dart';
import '../../widgets/notices/notices_feed_view.dart';

/// Standalone Notices Page hosting [NoticesFeedView] for direct navigation.
class NoticesPage extends StatelessWidget {
  final Firm firm;
  final String uid;
  final String userName;
  final String userRole;
  final String? departmentId;
  final bool isAdminOrLead;

  const NoticesPage({
    super.key,
    required this.firm,
    required this.uid,
    required this.userName,
    required this.userRole,
    this.departmentId,
    this.isAdminOrLead = false,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;

    return Scaffold(
      backgroundColor: tokens.canvas,
      appBar: AppBar(
        backgroundColor: tokens.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: tokens.border),
        ),
        title: Text(
          'Notices',
          style: TextStyle(
            color: tokens.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: NoticesFeedView(
              firm: firm,
              uid: uid,
              userName: userName,
              userRole: userRole,
              departmentId: departmentId,
              isAdminOrLead: isAdminOrLead,
            ),
          ),
        ),
      ),
    );
  }
}
