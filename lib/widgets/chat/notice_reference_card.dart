import 'package:flutter/material.dart';

import '../../models/firm.dart';
import '../../models/notice_model.dart';
import '../../screens/notices/notice_detail_screen.dart';
import '../../services/notices_service.dart';
import '../../theme/pc_tokens.dart';

/// Compact notice reference card rendered inside chat message bubbles when
/// [noticeId] is present. Only `noticeId` is stored on the message; all
/// metadata (title, author, date) is fetched live via [NoticesService] so
/// audience permissions (enforced in Firestore rules), edits, and deletions
/// are always respected without leaking restricted content.
class NoticeReferenceCard extends StatefulWidget {
  final String firmId;
  final String noticeId;
  final String currentUid;
  final String currentUserName;
  final String currentUserRole;
  final String? userDepartmentId;
  final Firm? firm;
  final Color primaryColor;
  final bool isMine;
  final Color bubbleFgText;
  final Stream<NoticeReferenceResult>? referenceStream;

  const NoticeReferenceCard({
    super.key,
    required this.firmId,
    required this.noticeId,
    required this.currentUid,
    required this.currentUserName,
    this.currentUserRole = 'employee',
    this.userDepartmentId,
    this.firm,
    required this.primaryColor,
    required this.isMine,
    required this.bubbleFgText,
    this.referenceStream,
  });

  @override
  State<NoticeReferenceCard> createState() => _NoticeReferenceCardState();
}

class _NoticeReferenceCardState extends State<NoticeReferenceCard> {
  late Stream<NoticeReferenceResult> _stream;

  @override
  void initState() {
    super.initState();
    _stream = _buildStream();
  }

  @override
  void didUpdateWidget(covariant NoticeReferenceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.firmId != widget.firmId ||
        oldWidget.noticeId != widget.noticeId ||
        oldWidget.currentUid != widget.currentUid ||
        oldWidget.userDepartmentId != widget.userDepartmentId ||
        oldWidget.referenceStream != widget.referenceStream) {
      _stream = _buildStream();
    }
  }

  Stream<NoticeReferenceResult> _buildStream() {
    if (widget.referenceStream != null) {
      return widget.referenceStream!;
    }
    return NoticesService.instance.streamNoticeForReference(
      firmId: widget.firmId,
      noticeId: widget.noticeId,
      uid: widget.currentUid,
      departmentId: widget.userDepartmentId,
    );
  }

  String _formatDate(DateTime dt) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final local = dt.toLocal();
    return '${local.day} ${months[local.month - 1]} ${local.year}';
  }

  void _openFullNotice(NoticeModel notice) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => NoticeDetailScreen(
          notice: notice,
          firm: widget.firm,
          firmId: widget.firmId,
          currentUid: widget.currentUid,
          currentUserName: widget.currentUserName,
          currentUserRole: widget.currentUserRole,
          userDepartmentId: widget.userDepartmentId,
          primaryColor: widget.primaryColor,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final cardBg = widget.isMine
        ? Colors.black.withValues(alpha: 0.16)
        : tokens.surfaceSubtle;
    final borderColor = widget.isMine
        ? widget.bubbleFgText.withValues(alpha: 0.24)
        : tokens.border;
    final titleColor = widget.isMine ? widget.bubbleFgText : tokens.textPrimary;
    final subColor = widget.isMine
        ? widget.bubbleFgText.withValues(alpha: 0.80)
        : tokens.textSecondary;

    return StreamBuilder<NoticeReferenceResult>(
      stream: _stream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: subColor,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Loading notice…',
                  style: TextStyle(color: subColor, fontSize: 12),
                ),
              ],
            ),
          );
        }

        final result = snapshot.data ??
            const NoticeReferenceResult.notAvailableToUser();

        if (result.status == NoticeReferenceStatus.notAvailableToUser) {
          return _buildRestrictedCard(
            bg: cardBg,
            border: borderColor,
            fg: subColor,
            icon: Icons.lock_outline_rounded,
            label: 'Notice not available to you',
          );
        }

        if (result.status == NoticeReferenceStatus.deletedOrRetracted ||
            result.notice == null) {
          return _buildRestrictedCard(
            bg: cardBg,
            border: borderColor,
            fg: subColor,
            icon: Icons.info_outline_rounded,
            label: 'Notice no longer available',
          );
        }

        final notice = result.notice!;
        return Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _openFullNotice(notice),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: borderColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.campaign_rounded,
                        size: 13,
                        color: widget.isMine
                            ? widget.bubbleFgText
                            : widget.primaryColor,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        notice.type.label.toUpperCase(),
                        style: TextStyle(
                          color: widget.isMine
                              ? widget.bubbleFgText
                              : widget.primaryColor,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.4,
                        ),
                      ),
                      if (notice.isEdited) ...[
                        const SizedBox(width: 6),
                        Text(
                          '• Edited',
                          style: TextStyle(
                            color: subColor,
                            fontSize: 10,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ],
                      const Spacer(),
                      Icon(
                        Icons.open_in_new_rounded,
                        size: 13,
                        color: subColor,
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    notice.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: titleColor,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${notice.authorName} • ${_formatDate(notice.createdAt)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: subColor,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildRestrictedCard({
    required Color bg,
    required Color border,
    required Color fg,
    required IconData icon,
    required String label,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: fg),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
