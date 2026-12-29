import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/active_chat_selection.dart';
import '../../models/department.dart';
import '../../models/firm.dart';
import '../../models/notice_model.dart';
import '../../providers/admin/admin_workspace_nav_provider.dart';
import '../../screens/employee/channel_chat_screen.dart';
import '../../screens/employee/firm_chat_screen.dart';
import '../../services/db_service.dart';
import '../../services/notices_service.dart';
import '../../theme/pc_tokens.dart';
import '../chat/unified_chat_view.dart';

/// Holds a pending notice attachment selected via "Discuss in chat" so an
/// embedded Web Admin/Employee chat pane opens with that notice pre-attached.
final pendingDiscussNoticeProvider = StateProvider<NoticeModel?>((ref) => null);

/// Launches a conversation picker from any notice ("Discuss in chat") and opens
/// the chosen channel or DM with [notice] pre-attached in the message composer.
class DiscussNoticeSheet extends StatefulWidget {
  final Firm firm;
  final NoticeModel notice;
  final String currentUid;
  final String currentUserName;
  final String currentUserRole;
  final String? userDepartmentId;
  final ValueChanged<ActiveChatSelection>? onOpenInlineChat;

  const DiscussNoticeSheet({
    super.key,
    required this.firm,
    required this.notice,
    required this.currentUid,
    required this.currentUserName,
    this.currentUserRole = 'employee',
    this.userDepartmentId,
    this.onOpenInlineChat,
  });

  static Future<void> show(
    BuildContext context, {
    required Firm firm,
    required NoticeModel notice,
    required String currentUid,
    required String currentUserName,
    String currentUserRole = 'employee',
    String? userDepartmentId,
    ValueChanged<ActiveChatSelection>? onOpenInlineChat,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DiscussNoticeSheet(
        firm: firm,
        notice: notice,
        currentUid: currentUid,
        currentUserName: currentUserName,
        currentUserRole: currentUserRole,
        userDepartmentId: userDepartmentId,
        onOpenInlineChat: onOpenInlineChat,
      ),
    );
  }

  @override
  State<DiscussNoticeSheet> createState() => _DiscussNoticeSheetState();
}

class _DiscussNoticeSheetState extends State<DiscussNoticeSheet> {
  Department? _userDept;
  List<Map<String, dynamic>> _projects = const [];
  bool _loading = true;

  bool get _canPostInAllStaff {
    final r = widget.currentUserRole.toLowerCase();
    return r == 'admin' || r == 'super_admin' || r == 'lead';
  }

  @override
  void initState() {
    super.initState();
    _loadDestinations();
  }

  Future<void> _loadDestinations() async {
    try {
      Department? dept;
      if (widget.userDepartmentId != null &&
          widget.userDepartmentId!.isNotEmpty) {
        dept = await DBService.instance
            .getDepartment(widget.firm.firmId, widget.userDepartmentId!);
      }

      List<Map<String, dynamic>> projs = const [];
      try {
        projs = await DBService.instance
            .streamProjectConversationsForUser(
              widget.firm.firmId,
              widget.currentUid,
            )
            .first
            .timeout(const Duration(seconds: 4));
      } catch (_) {}

      if (mounted) {
        setState(() {
          _userDept = dept;
          _projects = projs;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _selectDestination(
    BuildContext context,
    ActiveChatSelection selection,
  ) {
    final navigator = Navigator.of(context);
    final ref = ProviderScope.containerOf(context, listen: false);
    ref.read(pendingDiscussNoticeProvider.notifier).state = widget.notice;

    navigator.pop();

    if (widget.onOpenInlineChat != null) {
      widget.onOpenInlineChat!(selection);
      return;
    }

    final role = widget.currentUserRole.toLowerCase();
    if (role == 'admin' || role == 'super_admin') {
      ref.read(adminWorkspaceNavProvider.notifier).setActiveChat(selection);
      context.go('/admin/chat');
      return;
    }

    // Fallback push route (e.g., Mobile Notices tab)
    if (selection.kind == UnifiedChatKind.general) {
      navigator.push(
        MaterialPageRoute(
          builder: (_) => FirmChatScreen(
            firmId: widget.firm.firmId,
            uid: widget.currentUid,
            name: widget.currentUserName,
          ),
        ),
      );
      return;
    }

    if (selection.kind == UnifiedChatKind.direct) {
      navigator.push(
        MaterialPageRoute(
          builder: (_) => UnifiedChatView(
            kind: UnifiedChatKind.direct,
            firmId: widget.firm.firmId,
            firm: widget.firm,
            conversationId: selection.conversationId,
            title: selection.title,
            subtitle: selection.subtitle,
            otherUserId: selection.otherUserId,
            otherUserImage: selection.otherUserImage,
            currentUid: widget.currentUid,
            currentUserName: widget.currentUserName,
            currentUserRole: widget.currentUserRole,
            primaryColor: Theme.of(context).colorScheme.primary,
          ),
        ),
      );
      return;
    }

    final channelType = switch (selection.kind) {
      UnifiedChatKind.allStaff => ChannelType.allStaff,
      UnifiedChatKind.project => ChannelType.project,
      _ => ChannelType.department,
    };

    navigator.push(
      MaterialPageRoute(
        builder: (_) => ChannelChatScreen(
          channelType: channelType,
          firmId: widget.firm.firmId,
          conversationId: selection.conversationId,
          title: selection.title,
          uid: widget.currentUid,
          userName: widget.currentUserName,
          departmentId: selection.departmentId,
          projectId: selection.projectId,
          projectOwnerUid: selection.projectOwnerUid,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final dmParts = [widget.currentUid, widget.notice.authorId]..sort();
    final dmConvId = '${dmParts[0]}_${dmParts[1]}';

    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.72,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
                child: Row(
                  children: [
                    Icon(Icons.forum_outlined, color: tokens.primary, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Discuss Notice in Chat',
                            style: TextStyle(
                              color: tokens.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            widget.notice.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: tokens.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close_rounded, color: tokens.textMuted),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              Divider(color: tokens.border, height: 1),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    children: [
                      ListTile(
                        leading: CircleAvatar(
                          backgroundColor: tokens.primarySoft,
                          child: Icon(
                            Icons.tag_rounded,
                            color: tokens.primary,
                            size: 18,
                          ),
                        ),
                        title: Text(
                          'General Team Chat',
                          style: TextStyle(
                            color: tokens.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          'Discuss with everyone in ${widget.firm.name}',
                          style: TextStyle(color: tokens.textMuted, fontSize: 12),
                        ),
                        onTap: () => _selectDestination(
                          context,
                          ActiveChatSelection.general(
                            widget.firm.firmId,
                            widget.firm.name,
                          ),
                        ),
                      ),
                      if (_canPostInAllStaff)
                        ListTile(
                          leading: CircleAvatar(
                            backgroundColor: tokens.infoSoft,
                            child: Icon(
                              Icons.campaign_rounded,
                              color: tokens.infoAccent,
                              size: 18,
                            ),
                          ),
                          title: Text(
                            '#all-staff',
                            style: TextStyle(
                              color: tokens.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            'Official firm-wide announcement channel',
                            style:
                                TextStyle(color: tokens.textMuted, fontSize: 12),
                          ),
                          onTap: () => _selectDestination(
                            context,
                            ActiveChatSelection.allStaff(),
                          ),
                        ),
                      if (_userDept != null)
                        ListTile(
                          leading: CircleAvatar(
                            backgroundColor: tokens.primarySoft,
                            child: Icon(
                              Icons.corporate_fare_rounded,
                              color: tokens.primary,
                              size: 18,
                            ),
                          ),
                          title: Text(
                            _userDept!.name,
                            style: TextStyle(
                              color: tokens.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            'Your department channel',
                            style:
                                TextStyle(color: tokens.textMuted, fontSize: 12),
                          ),
                          onTap: () => _selectDestination(
                            context,
                            ActiveChatSelection(
                              kind: UnifiedChatKind.department,
                              conversationId: _userDept!.conversationId,
                              title: _userDept!.name,
                              subtitle: 'Department',
                              departmentId: _userDept!.deptId,
                            ),
                          ),
                        ),
                      ..._projects.map(
                        (p) {
                          final convId = (p['conversationId'] ?? p['id'] ?? '').toString();
                          final pName = (p['name'] as String?) ?? 'Project Group';
                          final pId = (p['projectId'] ?? p['id'] ?? convId).toString();
                          final ownerUid = p['ownerUid'] as String?;
                          return ListTile(
                            leading: CircleAvatar(
                              backgroundColor: tokens.projectSoft,
                              child: Icon(
                                Icons.work_outline_rounded,
                                color: tokens.projectAccent,
                                size: 18,
                              ),
                            ),
                            title: Text(
                              pName,
                              style: TextStyle(
                                color: tokens.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              'Project group',
                              style: TextStyle(
                                color: tokens.textMuted,
                                fontSize: 12,
                              ),
                            ),
                            onTap: () => _selectDestination(
                              context,
                              ActiveChatSelection(
                                kind: UnifiedChatKind.project,
                                conversationId: convId,
                                title: pName,
                                subtitle: 'Project Group',
                                projectId: pId,
                                projectOwnerUid: ownerUid,
                              ),
                            ),
                          );
                        },
                      ),
                      if (widget.notice.authorId.isNotEmpty &&
                          widget.notice.authorId != widget.currentUid)
                        ListTile(
                          leading: CircleAvatar(
                            backgroundColor: tokens.surfaceSubtle,
                            child: Icon(
                              Icons.person_outline_rounded,
                              color: tokens.textSecondary,
                              size: 18,
                            ),
                          ),
                          title: Text(
                            'Message ${widget.notice.authorName}',
                            style: TextStyle(
                              color: tokens.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            'Direct message to notice author',
                            style:
                                TextStyle(color: tokens.textMuted, fontSize: 12),
                          ),
                          onTap: () => _selectDestination(
                            context,
                            ActiveChatSelection(
                              kind: UnifiedChatKind.direct,
                              conversationId: dmConvId,
                              title: widget.notice.authorName,
                              subtitle: 'Direct Message',
                              otherUserId: widget.notice.authorId,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Bottom sheet allowing a user to pick any published notice in their audience
/// to attach (`noticeId` only) inside [ChatComposerWidget].
class AttachNoticePickerSheet extends StatelessWidget {
  final String firmId;
  final String uid;
  final String? departmentId;
  final ValueChanged<NoticeModel> onSelectNotice;

  const AttachNoticePickerSheet({
    super.key,
    required this.firmId,
    required this.uid,
    this.departmentId,
    required this.onSelectNotice,
  });

  static Future<void> show(
    BuildContext context, {
    required String firmId,
    required String uid,
    String? departmentId,
    required ValueChanged<NoticeModel> onSelectNotice,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AttachNoticePickerSheet(
        firmId: firmId,
        uid: uid,
        departmentId: departmentId,
        onSelectNotice: onSelectNotice,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;

    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.70,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.campaign_outlined,
                      color: tokens.primary,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Attach Notice',
                        style: TextStyle(
                          color: tokens.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close_rounded, color: tokens.textMuted),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              Divider(color: tokens.border, height: 1),
              Flexible(
                child: StreamBuilder<NoticeFeedSnapshot>(
                  stream: NoticesService.instance.streamAudienceNotices(
                    firmId: firmId,
                    uid: uid,
                    departmentId: departmentId,
                    limit: 25,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting &&
                        !snapshot.hasData) {
                      return const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    final notices = snapshot.data?.notices ?? const [];
                    if (notices.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No published notices available in your audience.',
                          style: TextStyle(color: tokens.textSecondary),
                        ),
                      );
                    }

                    return ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      itemCount: notices.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: tokens.border),
                      itemBuilder: (ctx, i) {
                        final n = notices[i];
                        return ListTile(
                          leading: CircleAvatar(
                            backgroundColor: tokens.primarySoft,
                            child: Icon(
                              Icons.campaign_rounded,
                              size: 18,
                              color: tokens.primary,
                            ),
                          ),
                          title: Text(
                            n.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: tokens.textPrimary,
                              fontWeight: FontWeight.w600,
                              fontSize: 13.5,
                            ),
                          ),
                          subtitle: Text(
                            '${n.authorName} • ${n.audienceSummary}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: tokens.textMuted,
                              fontSize: 12,
                            ),
                          ),
                          onTap: () {
                            Navigator.pop(ctx);
                            onSelectNotice(n);
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
