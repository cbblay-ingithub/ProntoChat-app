import 'package:flutter/material.dart';
import '../../models/notice_model.dart';
import '../../services/media_service.dart';
import '../../theme/pc_tokens.dart';
import '../common/pc_avatar.dart';

/// Clean light-mode feed card for displaying a notice preview.
class NoticeCard extends StatelessWidget {
  final NoticeModel notice;
  final DateTime? lastSeenAt;
  final bool? isUnread;
  final Color primaryColor;
  final VoidCallback onTap;
  final VoidCallback? onDiscuss;

  const NoticeCard({
    super.key,
    required this.notice,
    this.lastSeenAt,
    this.isUnread,
    required this.primaryColor,
    required this.onTap,
    this.onDiscuss,
  });

  String _formatRelativeTime(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${dt.day}/${dt.month}/${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final accent = Theme.of(context).colorScheme.primary;
    final unread = isUnread ?? notice.isNewFor(lastSeenAt);
    final priority = notice.priority;
    final isUrgent = priority == NoticePriority.urgent;
    final expiry = notice.expiryLabel;

    final borderColor = isUrgent ? tokens.urgentBorder : tokens.border;
    final authorDisplay = notice.authorDepartment.isNotEmpty
        ? '${notice.authorName} • ${notice.authorDepartment}'
        : (notice.authorLabel.isNotEmpty
            ? '${notice.authorName} • ${notice.authorLabel}'
            : notice.authorName);

    return Material(
      color: tokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: borderColor, width: isUrgent ? 1.3 : 1.0),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (notice.media.isNotEmpty)
              SizedBox(
                height: 156,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.network(
                      MediaService.instance.urlFor(
                        notice.media.first,
                        MediaVariant.noticeCard,
                      ),
                      fit: BoxFit.cover,
                      loadingBuilder: (context, child, progress) {
                        if (progress == null) return child;
                        return Container(
                          color: tokens.textPrimary,
                          child: Center(
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: tokens.surface.withValues(alpha: 0.75),
                            ),
                          ),
                        );
                      },
                      errorBuilder: (context, error, stackTrace) {
                        return Container(
                          color: tokens.textPrimary,
                          child: Center(
                            child: Icon(
                              Icons.broken_image_outlined,
                              color: tokens.surface.withValues(alpha: 0.6),
                              size: 30,
                            ),
                          ),
                        );
                      },
                    ),
                    if (notice.media.length > 1)
                      Positioned(
                        top: 10,
                        right: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.photo_library_outlined,
                                color: tokens.surface,
                                size: 12,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '+${notice.media.length - 1}',
                                style: TextStyle(
                                  color: tokens.surface,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (unread) ...[
                        Container(
                          width: 8,
                          height: 8,
                          margin: const EdgeInsets.only(right: 7),
                          decoration: BoxDecoration(
                            color: accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                      _PriorityTag(priority: priority, tokens: tokens),
                      const SizedBox(width: 6),
                      if (notice.pinned) ...[
                        Container(
                          margin: const EdgeInsets.only(right: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.surfaceSubtle,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: tokens.border),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.push_pin_rounded,
                                color: tokens.textSecondary,
                                size: 11,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'Pinned',
                                style: TextStyle(
                                  color: tokens.textSecondary,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.surfaceSubtle,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            notice.audienceSummary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: tokens.textSecondary,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _formatRelativeTime(notice.createdAt),
                        style: TextStyle(color: tokens.textMuted, fontSize: 11),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    notice.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tokens.textPrimary,
                      fontSize: 15.5,
                      fontWeight: unread ? FontWeight.w800 : FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    notice.body,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tokens.textSecondary,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      PcAvatar(
                        name: notice.authorName,
                        radius: 11,
                        backgroundColor: tokens.primarySoft,
                        foregroundColor: tokens.textPrimary,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          authorDisplay,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (notice.hasAttachments) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.surfaceSubtle,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                notice.media.isNotEmpty
                                    ? Icons.image_outlined
                                    : Icons.attach_file_rounded,
                                size: 12,
                                color: tokens.textMuted,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '${notice.attachmentCount}',
                                style: TextStyle(
                                  color: tokens.textMuted,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (expiry != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          expiry,
                          style: TextStyle(
                            color: tokens.textMuted,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                      if (onDiscuss != null) ...[
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: onDiscuss,
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.primarySoft,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: tokens.primaryBorder),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.forum_outlined,
                                  size: 12.5,
                                  color: tokens.primary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'Discuss in chat',
                                  style: TextStyle(
                                    color: tokens.primary,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PriorityTag extends StatelessWidget {
  final NoticePriority priority;
  final PcTokens tokens;

  const _PriorityTag({required this.priority, required this.tokens});

  @override
  Widget build(BuildContext context) {
    final Color bg;
    final Color border;
    final Color fg;

    switch (priority) {
      case NoticePriority.urgent:
        bg = tokens.urgentBg;
        border = tokens.urgentBorder;
        fg = tokens.urgentText;
        break;
      case NoticePriority.important:
        bg = tokens.primarySoft;
        border = tokens.primaryBorder;
        fg = tokens.textPrimary;
        break;
      case NoticePriority.info:
        bg = tokens.surfaceSubtle;
        border = tokens.border;
        fg = tokens.textSecondary;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border),
      ),
      child: Text(
        priority.label,
        style: TextStyle(
          color: fg,
          fontSize: 10,
          fontWeight: priority == NoticePriority.info
              ? FontWeight.w600
              : FontWeight.w700,
        ),
      ),
    );
  }
}

/// Skeleton placeholder card matching the real [NoticeCard] layout.
class NoticeSkeletonCard extends StatelessWidget {
  const NoticeSkeletonCard({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final barColor = tokens.surfaceSubtle;

    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _SkeletonBox(width: 54, height: 18, color: barColor, radius: 6),
              const SizedBox(width: 6),
              _SkeletonBox(width: 72, height: 18, color: barColor, radius: 6),
              const Spacer(),
              _SkeletonBox(width: 42, height: 12, color: barColor, radius: 4),
            ],
          ),
          const SizedBox(height: 12),
          _SkeletonBox(
            width: double.infinity,
            height: 16,
            color: barColor,
            radius: 5,
          ),
          const SizedBox(height: 8),
          _SkeletonBox(
            width: double.infinity,
            height: 12,
            color: barColor,
            radius: 4,
          ),
          const SizedBox(height: 5),
          _SkeletonBox(width: 210, height: 12, color: barColor, radius: 4),
          const SizedBox(height: 14),
          Row(
            children: [
              _SkeletonBox(width: 22, height: 22, color: barColor, radius: 11),
              const SizedBox(width: 8),
              _SkeletonBox(width: 130, height: 12, color: barColor, radius: 4),
            ],
          ),
        ],
      ),
    );
  }
}

class _SkeletonBox extends StatelessWidget {
  final double width;
  final double height;
  final Color color;
  final double radius;

  const _SkeletonBox({
    required this.width,
    required this.height,
    required this.color,
    required this.radius,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}
