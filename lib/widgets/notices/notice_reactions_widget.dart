import 'package:flutter/material.dart';
import '../../services/notices_service.dart';
import '../../theme/pc_tokens.dart';

/// Interactive reaction bar supporting the limited emoji set:
/// 👍, ✅, ❤️, 🎉, 👀 stored as a compact map on the notice document.
class NoticeReactionsWidget extends StatefulWidget {
  final String firmId;
  final String noticeId;
  final String currentUid;
  final Color primaryColor;
  final Map<String, String> initialReactions;

  const NoticeReactionsWidget({
    super.key,
    required this.firmId,
    required this.noticeId,
    required this.currentUid,
    required this.primaryColor,
    this.initialReactions = const {},
  });

  @override
  State<NoticeReactionsWidget> createState() => _NoticeReactionsWidgetState();
}

class _NoticeReactionsWidgetState extends State<NoticeReactionsWidget> {
  late Map<String, String> _reactionsMap;
  bool _isToggling = false;

  @override
  void initState() {
    super.initState();
    _reactionsMap = Map<String, String>.from(widget.initialReactions);
  }

  @override
  void didUpdateWidget(covariant NoticeReactionsWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.noticeId != widget.noticeId ||
        oldWidget.initialReactions != widget.initialReactions) {
      _reactionsMap = Map<String, String>.from(widget.initialReactions);
    }
  }

  Map<String, int> get _counts {
    final counts = {for (final e in NoticesService.allowedEmojis) e: 0};
    for (final emoji in _reactionsMap.values) {
      if (counts.containsKey(emoji)) {
        counts[emoji] = counts[emoji]! + 1;
      }
    }
    return counts;
  }

  String? get _userEmoji => _reactionsMap[widget.currentUid];

  Future<void> _handleEmojiTap(String emoji) async {
    if (_isToggling) return;
    setState(() => _isToggling = true);

    final previousMap = Map<String, String>.from(_reactionsMap);
    final previousEmoji = _userEmoji;
    final isRemoving = previousEmoji == emoji;

    setState(() {
      if (isRemoving) {
        _reactionsMap.remove(widget.currentUid);
      } else {
        _reactionsMap[widget.currentUid] = emoji;
      }
    });

    try {
      await NoticesService.instance.toggleReaction(
        firmId: widget.firmId,
        noticeId: widget.noticeId,
        uid: widget.currentUid,
        emoji: emoji,
        currentEmoji: previousEmoji,
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _reactionsMap = previousMap;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isToggling = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final counts = _counts;
    final userEmoji = _userEmoji;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Reactions',
            style: TextStyle(
              color: tokens.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: NoticesService.allowedEmojis.map((emoji) {
              final isSelected = userEmoji == emoji;
              final count = counts[emoji] ?? 0;

              return InkWell(
                onTap: () => _handleEmojiTap(emoji),
                borderRadius: BorderRadius.circular(20),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: isSelected ? tokens.primarySoft : tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: isSelected ? tokens.primaryBorder : tokens.border,
                      width: isSelected ? 1.4 : 1.0,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        emoji,
                        style: const TextStyle(fontSize: 18),
                      ),
                      if (count > 0) ...[
                        const SizedBox(width: 6),
                        Text(
                          '$count',
                          style: TextStyle(
                            color: isSelected
                                ? tokens.textPrimary
                                : tokens.textSecondary,
                            fontSize: 13,
                            fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}
