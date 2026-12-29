import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/chat_message.dart';
import '../../models/chat_polish_models.dart';
import '../../models/firm.dart';
import '../../services/db_service.dart';
import '../../services/notices_service.dart';
import '../../theme/pc_tokens.dart';
import '../common/pc_avatar.dart';
import 'image_bubble.dart';
import 'notice_reference_card.dart';
import 'poll_bubble_widget.dart';

class MessageBubbleWidget extends StatelessWidget {
  final ChatMessage message;
  final bool isMine;
  final bool isDirectChat;
  final bool showReadReceipts;
  final ReadPointer? otherReadPointer;
  final Map<String, ReadPointer>? groupReadPointers;
  final bool isConsecutive;
  final Color primaryColor;
  final bool canPin;
  final bool isPinned;
  final ValueChanged<ChatMessage> onReply;
  final void Function(ChatMessage message, String emoji)? onToggleReaction;
  final void Function(ChatMessage message, Duration duration) onPin;
  final ValueChanged<ChatMessage>? onUnpin;
  final ValueChanged<ChatMessage> onEdit;
  final ValueChanged<ChatMessage> onDelete;
  final ValueChanged<ChatMessage>? onRetry;
  final ValueChanged<String> onJumpToQuoted;
  final String currentUid;
  final String currentUserName;
  final String? firmId;
  final String? noticeFirmId;
  final Firm? firm;
  final String? userDepartmentId;
  final String? conversationId;
  final String currentUserRole;
  final List<Map<String, String>> participants;
  final bool isHighlighted;
  final Stream<NoticeReferenceResult>? noticeReferenceStream;

  const MessageBubbleWidget({
    super.key,
    required this.message,
    required this.isMine,
    required this.isDirectChat,
    required this.showReadReceipts,
    this.otherReadPointer,
    this.groupReadPointers,
    required this.isConsecutive,
    required this.primaryColor,
    required this.canPin,
    this.isPinned = false,
    required this.onReply,
    this.onToggleReaction,
    required this.onPin,
    this.onUnpin,
    required this.onEdit,
    required this.onDelete,
    this.onRetry,
    required this.onJumpToQuoted,
    this.currentUid = '',
    this.currentUserName = '',
    this.firmId,
    this.noticeFirmId,
    this.firm,
    this.userDepartmentId,
    this.conversationId,
    this.currentUserRole = 'employee',
    this.participants = const [],
    this.isHighlighted = false,
    this.noticeReferenceStream,
  });

  String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  void _showPinDurationDialog(BuildContext context) {
    final tokens = context.pcTokens;
    showModalBottomSheet(
      context: context,
      backgroundColor: tokens.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      Icons.push_pin_rounded,
                      color: tokens.warningAccent,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Choose Pin Duration',
                      style: TextStyle(
                        color: tokens.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
                child: Text(
                  'Messages cannot be pinned indefinitely. Newly pinned messages take precedence.',
                  style: TextStyle(color: tokens.textMuted, fontSize: 12),
                ),
              ),
              Divider(color: tokens.border, height: 1),
              ListTile(
                leading: Icon(Icons.timer_outlined, color: tokens.infoAccent),
                title: Text(
                  '3 Hours',
                  style: TextStyle(color: tokens.textPrimary),
                ),
                subtitle: Text(
                  'Keep pinned for a few hours',
                  style: TextStyle(color: tokens.textMuted, fontSize: 11),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onPin(message, const Duration(hours: 3));
                },
              ),
              ListTile(
                leading: Icon(Icons.today_rounded, color: tokens.warningAccent),
                title: Text(
                  '24 Hours (1 Day)',
                  style: TextStyle(color: tokens.textPrimary),
                ),
                subtitle: Text(
                  'Keep pinned until tomorrow',
                  style: TextStyle(color: tokens.textMuted, fontSize: 11),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onPin(message, const Duration(hours: 24));
                },
              ),
              ListTile(
                leading: Icon(Icons.date_range_rounded, color: tokens.projectAccent),
                title: Text(
                  '7 Days (1 Week)',
                  style: TextStyle(color: tokens.textPrimary),
                ),
                subtitle: Text(
                  'Keep pinned for the entire week',
                  style: TextStyle(color: tokens.textMuted, fontSize: 11),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onPin(message, const Duration(days: 7));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showMessageActions(BuildContext context) {
    if (message.deleted) return;
    final tokens = context.pcTokens;

    final myReaction = currentUid.isNotEmpty
        ? message.reactions[currentUid]
        : null;

    showModalBottomSheet(
      context: context,
      backgroundColor: tokens.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Wrap(
          children: [
            if (onToggleReaction != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: DBService.allowedChatReactions.map((emoji) {
                    final selected = myReaction == emoji;
                    return InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () {
                        Navigator.pop(ctx);
                        HapticFeedback.selectionClick();
                        onToggleReaction!(message, emoji);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? tokens.primarySoft
                              : tokens.surfaceSubtle,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: selected
                                ? tokens.primaryBorder
                                : tokens.border,
                          ),
                        ),
                        child: Text(emoji, style: const TextStyle(fontSize: 18)),
                      ),
                    );
                  }).toList(growable: false),
                ),
              ),
            ListTile(
              leading: Icon(Icons.reply_rounded, color: tokens.primary),
              title: Text('Reply', style: TextStyle(color: tokens.textPrimary)),
              onTap: () {
                Navigator.pop(ctx);
                onReply(message);
              },
            ),
            if (isPinned && canPin)
              ListTile(
                leading: Icon(Icons.push_pin_rounded, color: tokens.warningAccent),
                title: Text(
                  'Unpin Message',
                  style: TextStyle(color: tokens.textPrimary),
                ),
                subtitle: Text(
                  'Remove from pinned messages banner',
                  style: TextStyle(color: tokens.textMuted, fontSize: 11),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onUnpin?.call(message);
                },
              )
            else if (canPin)
              ListTile(
                leading: Icon(
                  Icons.push_pin_outlined,
                  color: tokens.warningAccent,
                ),
                title: Text(
                  'Pin Message',
                  style: TextStyle(color: tokens.textPrimary),
                ),
                subtitle: Text(
                  'Select a duration (hours, day, or week)',
                  style: TextStyle(color: tokens.textMuted, fontSize: 11),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _showPinDurationDialog(context);
                },
              ),
            if (isMine && !message.deleted) ...[
              ListTile(
                leading: Icon(Icons.edit_outlined, color: tokens.online),
                title: Text(
                  'Edit Message',
                  style: TextStyle(color: tokens.textPrimary),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onEdit(message);
                },
              ),
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: tokens.urgentText),
                title: Text(
                  'Delete Message',
                  style: TextStyle(color: tokens.urgentText),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onDelete(message);
                },
              ),
            ],
            if (message.isFailed && onRetry != null)
              ListTile(
                leading: Icon(Icons.refresh_rounded, color: tokens.warningAccent),
                title: Text(
                  'Retry Sending',
                  style: TextStyle(color: tokens.textPrimary),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onRetry!(message);
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showSeenBySheet(BuildContext context) {
    if (isDirectChat || groupReadPointers == null) return;
    final tokens = context.pcTokens;

    final seenBy = groupReadPointers!.entries.where((e) {
      return e.key != message.senderId &&
          !e.value.lastReadAt.isBefore(message.timestamp);
    }).toList();

    showModalBottomSheet(
      context: context,
      backgroundColor: tokens.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Seen by ${seenBy.length}',
                style: TextStyle(
                  color: tokens.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              if (seenBy.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8.0),
                  child: Text(
                    'No participants have viewed this message yet.',
                    style: TextStyle(color: tokens.textMuted),
                  ),
                )
              else
                ListView.builder(
                  shrinkWrap: true,
                  itemCount: seenBy.length,
                  itemBuilder: (_, index) {
                    final item = seenBy[index];
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(
                        radius: 14,
                        backgroundColor: tokens.primarySoft,
                        child: Icon(
                          Icons.check_rounded,
                          size: 14,
                          color: tokens.primary,
                        ),
                      ),
                      title: Text(
                        item.key,
                        style: TextStyle(color: tokens.textPrimary),
                      ),
                      trailing: Text(
                        _formatTime(item.value.lastReadAt),
                        style: TextStyle(color: tokens.textMuted, fontSize: 11),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTickReceipt({
    required bool isDouble,
    required bool isRead,
    required Color fgText,
    required Color accentColor,
    required PcTokens tokens,
  }) {
    if (isRead) {
      return Padding(
        padding: const EdgeInsets.only(left: 5),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          decoration: BoxDecoration(
            color: tokens.surface,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            Icons.done_all_rounded,
            size: 12.5,
            color: accentColor,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(left: 5),
      child: Icon(
        isDouble ? Icons.done_all_rounded : Icons.check_rounded,
        size: 13.5,
        color: fgText.withValues(alpha: 0.72),
      ),
    );
  }

  Widget _buildReadStatusIcon(
    BuildContext context,
    PcTokens tokens,
    Color fgText,
    Color accentColor,
  ) {
    if (!isMine) return const SizedBox.shrink();

    if (message.isPending || message.hasPendingWrites) {
      return Padding(
        padding: const EdgeInsets.only(left: 6),
        child: SizedBox(
          width: 9,
          height: 9,
          child: CircularProgressIndicator(
            strokeWidth: 1.2,
            color: fgText.withValues(alpha: 0.7),
          ),
        ),
      );
    }

    if (message.isFailed) {
      return Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Icon(
          Icons.error_outline_rounded,
          size: 12,
          color: Theme.of(context).colorScheme.error,
        ),
      );
    }

    if (isDirectChat) {
      if (!showReadReceipts || otherReadPointer == null) {
        return _buildTickReceipt(
          isDouble: false,
          isRead: false,
          fgText: fgText,
          accentColor: accentColor,
          tokens: tokens,
        );
      }

      final isSeen = !otherReadPointer!.lastReadAt.isBefore(message.timestamp);
      return _buildTickReceipt(
        isDouble: true,
        isRead: isSeen,
        fgText: fgText,
        accentColor: accentColor,
        tokens: tokens,
      );
    }

    final otherPointers = groupReadPointers?.entries
            .where((e) => e.key != message.senderId)
            .toList() ??
        const [];

    if (!showReadReceipts || otherPointers.isEmpty) {
      return _buildTickReceipt(
        isDouble: false,
        isRead: false,
        fgText: fgText,
        accentColor: accentColor,
        tokens: tokens,
      );
    }

    final seenCount = otherPointers
        .where((e) => !e.value.lastReadAt.isBefore(message.timestamp))
        .length;
    final hasAnySeen = seenCount > 0;

    return GestureDetector(
      onTap: () => _showSeenBySheet(context),
      child: Tooltip(
        message: hasAnySeen
            ? 'Seen by $seenCount (tap to view)'
            : 'Delivered (tap to view)',
        child: _buildTickReceipt(
          isDouble: true,
          isRead: hasAnySeen,
          fgText: fgText,
          accentColor: accentColor,
          tokens: tokens,
        ),
      ),
    );
  }

  Widget _buildTextSpans(BuildContext context, PcTokens tokens, Color fgText) {
    if (message.deleted) {
      return Text(
        'Message deleted',
        style: TextStyle(
          color: isMine ? fgText.withValues(alpha: 0.7) : tokens.textMuted,
          fontSize: 14,
          fontStyle: FontStyle.italic,
        ),
      );
    }

    final text = message.text;
    if (message.mentions.isEmpty && !text.contains('@')) {
      return Text(
        text,
        style: TextStyle(color: fgText, fontSize: 14.5, height: 1.35),
      );
    }

    final List<InlineSpan> spans = [];
    final List<String> patterns = ['@all'];
    for (final m in message.mentions) {
      if (m.name.isNotEmpty && m.name != 'all') {
        patterns.add('@${RegExp.escape(m.name)}');
      }
    }
    patterns.add(r'@[a-zA-Z0-9_\-\.]+');
    final regex = RegExp(patterns.join('|'), caseSensitive: false);
    int lastEnd = 0;

    for (final match in regex.allMatches(text)) {
      if (match.start > lastEnd) {
        spans.add(
          TextSpan(
            text: text.substring(lastEnd, match.start),
            style: TextStyle(color: fgText, fontSize: 14.5, height: 1.35),
          ),
        );
      }

      final mentionText = match.group(0)!;
      final isAll = mentionText.toLowerCase() == '@all';

      spans.add(
        TextSpan(
          text: mentionText,
          style: TextStyle(
            color: isMine
                ? (isAll ? tokens.warningSoft : fgText)
                : (isAll ? tokens.warningAccent : tokens.primary),
            decoration: isMine ? TextDecoration.underline : null,
            fontWeight: FontWeight.w700,
            fontSize: 14.5,
            height: 1.35,
          ),
        ),
      );

      lastEnd = match.end;
    }

    if (lastEnd < text.length) {
      spans.add(
        TextSpan(
          text: text.substring(lastEnd),
          style: TextStyle(color: fgText, fontSize: 14.5, height: 1.35),
        ),
      );
    }

    return RichText(text: TextSpan(children: spans));
  }

  Widget _buildReactionChips(BuildContext context, PcTokens tokens) {
    final counts = <String, int>{};
    for (final emoji in message.reactions.values) {
      if (emoji.isNotEmpty) {
        counts[emoji] = (counts[emoji] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) return const SizedBox.shrink();

    final entries = counts.entries.toList(growable: false)
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        if (byCount != 0) return byCount;
        final idxA = DBService.allowedChatReactions.indexOf(a.key);
        final idxB = DBService.allowedChatReactions.indexOf(b.key);
        if (idxA != -1 && idxB != -1) return idxA.compareTo(idxB);
        return a.key.compareTo(b.key);
      });

    final myEmoji = currentUid.isNotEmpty ? message.reactions[currentUid] : null;

    return Padding(
      padding: EdgeInsets.only(
        top: 4,
        left: isMine ? 0 : 4,
        right: isMine ? 4 : 0,
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        alignment: isMine ? WrapAlignment.end : WrapAlignment.start,
        children: entries.map((entry) {
          final isSelected = myEmoji == entry.key;
          return Material(
            color: isSelected ? tokens.primarySoft : tokens.surface,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onToggleReaction == null
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      onToggleReaction!(message, entry.key);
                    },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: isSelected ? tokens.primaryBorder : tokens.border,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(entry.key, style: const TextStyle(fontSize: 13)),
                    if (entry.value > 1 || !isSelected) ...[
                      const SizedBox(width: 4),
                      Text(
                        '${entry.value}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: isSelected ? tokens.primary : tokens.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }).toList(growable: false),
      ),
    );
  }

  Widget _buildQuotedReply(PcTokens tokens, Color fgText) {
    final reply = message.replyTo;
    if (reply == null) return const SizedBox.shrink();

    return GestureDetector(
      onTap: () => onJumpToQuoted(reply.messageId),
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isMine
              ? Colors.black.withValues(alpha: 0.16)
              : tokens.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border(
            left: BorderSide(
              color: isMine ? fgText : primaryColor,
              width: 3,
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              reply.senderName.isNotEmpty ? reply.senderName : 'Colleague',
              style: TextStyle(
                color: isMine ? fgText : primaryColor,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              reply.snippet.isNotEmpty ? reply.snippet : 'Message',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isMine
                    ? fgText.withValues(alpha: 0.85)
                    : tokens.textSecondary,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final effectiveOutgoing = PcTokens.readableAccentOnLight(primaryColor);
    final bubbleColor = isMine ? effectiveOutgoing : tokens.surface;
    final fgText =
        isMine ? PcTokens.contrastOn(effectiveOutgoing) : tokens.textPrimary;

    final bool mentionsMe = !isMine &&
        currentUid.isNotEmpty &&
        message.mentions.any((m) => m.uid == currentUid || m.uid == 'all');

    final bool showGroupAvatarSlot = !isDirectChat && !isMine;
    String? senderAvatarUrl;
    if (showGroupAvatarSlot && !isConsecutive) {
      for (final p in participants) {
        if (p['uid'] == message.senderId) {
          final url = p['avatarUrl'];
          if (url != null && url.isNotEmpty) senderAvatarUrl = url;
          break;
        }
      }
    }

    final double maxBubbleWidth = math.min(
      MediaQuery.sizeOf(context).width * (showGroupAvatarSlot ? 0.68 : 0.76),
      620.0,
    );

    final Widget bubbleColumn = Column(
      crossAxisAlignment:
          isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!isMine && !isConsecutive)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 3, top: 6),
            child: Text(
              message.senderName.isNotEmpty ? message.senderName : 'Colleague',
              style: TextStyle(
                color: tokens.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        GestureDetector(
          onTap: isDirectChat ? null : () => _showSeenBySheet(context),
          onLongPress: () => _showMessageActions(context),
          onSecondaryTap: () => _showMessageActions(context),
          child: Container(
            constraints: BoxConstraints(maxWidth: maxBubbleWidth),
            margin: EdgeInsets.only(
              top: isConsecutive ? 2 : 3,
              bottom: 2,
              left: isMine ? 48 : 0,
              right: isMine ? 0 : (showGroupAvatarSlot ? 24 : 48),
            ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: bubbleColor,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(16),
                  topRight: const Radius.circular(16),
                  bottomLeft: Radius.circular(isMine ? 16 : 4),
                  bottomRight: Radius.circular(isMine ? 4 : 16),
                ),
                border: isHighlighted
                    ? Border.all(color: tokens.warningAccent, width: 2)
                    : mentionsMe
                        ? Border.all(color: tokens.primary, width: 1.4)
                        : (!isMine ? Border.all(color: tokens.border) : null),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (mentionsMe)
                    Container(
                      margin: const EdgeInsets.only(bottom: 5),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.primarySoft,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.alternate_email_rounded,
                            size: 10,
                            color: tokens.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Mentioned you',
                            style: TextStyle(
                              color: tokens.primary,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (isPinned)
                    Container(
                      margin: const EdgeInsets.only(bottom: 5),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: isMine
                            ? Colors.black.withValues(alpha: 0.16)
                            : tokens.warningSoft,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.push_pin_rounded,
                            size: 11,
                            color: isMine
                                ? tokens.warningSoft
                                : tokens.warningAccent,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Pinned',
                            style: TextStyle(
                              color: isMine
                                  ? tokens.warningSoft
                                  : tokens.warningAccent,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  _buildQuotedReply(tokens, fgText),
                  if (!message.deleted &&
                      message.noticeId != null &&
                      message.noticeId!.isNotEmpty)
                    NoticeReferenceCard(
                      firmId: noticeFirmId ?? firmId ?? firm?.firmId ?? '',
                      noticeId: message.noticeId!,
                      currentUid: currentUid,
                      currentUserName: currentUserName,
                      currentUserRole: currentUserRole,
                      userDepartmentId: userDepartmentId,
                      firm: firm,
                      primaryColor: effectiveOutgoing,
                      isMine: isMine,
                      bubbleFgText: fgText,
                      referenceStream: noticeReferenceStream,
                    ),
                  if (message.type == 'poll' && message.poll != null)
                    PollBubbleWidget(
                      message: message,
                      firmId: firmId,
                      conversationId: conversationId ?? '',
                      currentUid: currentUid,
                      currentUserRole: currentUserRole,
                      primaryColor: effectiveOutgoing,
                      isMine: isMine,
                      participants: participants,
                    )
                  else if (message.type == 'image' && message.media != null)
                    ImageBubbleWidget(
                      message: message,
                      isMine: isMine,
                      primaryColor: effectiveOutgoing,
                      captionWidget: message.text.isNotEmpty
                          ? _buildTextSpans(context, tokens, fgText)
                          : null,
                    )
                  else if (message.text.isNotEmpty ||
                      message.deleted ||
                      message.noticeId == null)
                    _buildTextSpans(context, tokens, fgText),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (message.editedAt != null && !message.deleted)
                        Text(
                          'edited ',
                          style: TextStyle(
                            color: isMine
                                ? fgText.withValues(alpha: 0.72)
                                : tokens.textMuted,
                            fontSize: 10,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      Text(
                        _formatTime(message.timestamp),
                        style: TextStyle(
                          color: isMine
                              ? fgText.withValues(alpha: 0.78)
                              : tokens.textMuted,
                          fontSize: 10,
                        ),
                      ),
                      _buildReadStatusIcon(
                        context,
                        tokens,
                        fgText,
                        effectiveOutgoing,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (!message.deleted && message.reactions.isNotEmpty)
            _buildReactionChips(context, tokens),
        ],
    );

    final Widget bubble = Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: showGroupAvatarSlot
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!isConsecutive)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, right: 8),
                    child: PcAvatar(
                      legacyUrl: senderAvatarUrl,
                      name: message.senderName.isNotEmpty
                          ? message.senderName
                          : 'Colleague',
                      radius: 13,
                      backgroundColor: tokens.primarySoft,
                      foregroundColor: tokens.primary,
                    ),
                  )
                else
                  const SizedBox(width: 34),
                Flexible(child: bubbleColumn),
              ],
            )
          : bubbleColumn,
    );

    if (!kIsWeb && !message.deleted) {
      return Dismissible(
        key: Key('reply_${message.messageId}'),
        direction: DismissDirection.startToEnd,
        dismissThresholds: const {DismissDirection.startToEnd: 0.22},
        movementDuration: const Duration(milliseconds: 160),
        confirmDismiss: (direction) async {
          HapticFeedback.selectionClick();
          onReply(message);
          return false;
        },
        background: Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.only(left: 16),
          child: Icon(Icons.reply_rounded, color: tokens.primary, size: 22),
        ),
        child: bubble,
      );
    }

    return bubble;
  }
}
