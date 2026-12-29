import 'dart:async';
import 'package:flutter/material.dart';
import '../../models/active_chat_selection.dart';
import '../../models/firm.dart';
import '../../models/membership.dart';
import '../../models/mention_inbox_item.dart';
import '../../models/notice_model.dart';
import '../../models/poll_model.dart';
import '../../screens/employee/channel_chat_screen.dart';
import '../../screens/employee/firm_chat_screen.dart';
import '../../screens/employee/mentions_screen.dart';
import '../../screens/notices/notice_composer_screen.dart';
import '../../screens/notices/notice_detail_screen.dart';
import '../../screens/notices/notices_page.dart';
import '../../services/db_service.dart';
import '../../services/notices_service.dart';
import '../../services/urgent_notice_notifier_service.dart';
import '../../theme/pc_tokens.dart';
import '../../widgets/chat/unified_chat_view.dart';
import '../../widgets/common/pc_logo.dart';
import '../../widgets/notices/discuss_notice_sheet.dart';
import '../../widgets/notices/notice_card.dart';
import '../../widgets/notices/notices_feed_view.dart';
import '../search_page.dart';

/// Home tab serving as a live workspace feed:
/// compact greeting, pinned/urgent notices, mentions, polls awaiting vote,
/// and latest notices.
class EmployeeHomeTab extends StatefulWidget {
  final String uid;
  final String userName;
  final Firm firm;
  final void Function(int tabIndex) onNavigateToTab;
  final ValueChanged<ActiveChatSelection>? onOpenChat;
  final bool isWideLayout;
  final Stream<Membership?>? memberStream;
  final Stream<List<MentionInboxItem>>? mentionsStream;
  final Future<List<AwaitingPollItem>> Function()? awaitingPollsLoader;
  final NoticesStreamFactory? noticesStreamFactory;
  final Stream<NoticeUserState>? noticeUserStateStream;
  final ValueChanged<String>? onFirstWeekStepDone;
  final VoidCallback? onDismissFirstWeek;

  const EmployeeHomeTab({
    super.key,
    required this.uid,
    required this.userName,
    required this.firm,
    required this.onNavigateToTab,
    this.onOpenChat,
    this.isWideLayout = false,
    this.memberStream,
    this.mentionsStream,
    this.awaitingPollsLoader,
    this.noticesStreamFactory,
    this.noticeUserStateStream,
    this.onFirstWeekStepDone,
    this.onDismissFirstWeek,
  });

  @override
  State<EmployeeHomeTab> createState() => _EmployeeHomeTabState();
}

class _EmployeeHomeTabState extends State<EmployeeHomeTab> {
  final ScrollController _scrollController = ScrollController();

  StreamSubscription? _memberSub;
  StreamSubscription<List<MentionInboxItem>>? _mentionsSub;
  Membership? _myMembership;
  bool _membershipResolved = false;
  int _feedRefreshSeed = 0;

  List<MentionInboxItem> _unreadMentions = const [];
  List<AwaitingPollItem> _awaitingPolls = const [];
  bool _isLoadingPolls = true;
  final Set<String> _votingPollIds = {};
  final Set<String> _optimisticFirstWeekDone = {};
  bool _optimisticFirstWeekDismissed = false;

  @override
  void initState() {
    super.initState();
    _mentionsSub = _resolveMentionsStream().listen(
      (items) {
        if (mounted) {
          setState(() => _unreadMentions = items);
        }
      },
      onError: (_) {},
    );

    final memberStream = widget.memberStream ??
        DBService.instance
            .streamMember(widget.firm.firmId, widget.uid)
            .map((doc) => doc.exists ? Membership.fromFirestore(doc) : null);

    _memberSub = memberStream.listen(
      (newMembership) {
        if (!mounted) return;
        final firstResolution = !_membershipResolved;
        final deptChanged =
            _myMembership?.departmentId != newMembership?.departmentId;
        setState(() {
          _myMembership = newMembership;
          _membershipResolved = true;
        });
        if (firstResolution || deptChanged) {
          _loadAwaitingPolls();
          if (widget.noticesStreamFactory == null) {
            UrgentNoticeNotifierService.instance.startListening(
              firmId: widget.firm.firmId,
              uid: widget.uid,
              userDepartmentId: newMembership?.departmentId,
              context: context,
              onOpenNotice: _openNoticeDetail,
            );
          }
        }
      },
      onError: (_) {
        if (mounted && !_membershipResolved) {
          setState(() => _membershipResolved = true);
          _loadAwaitingPolls();
        }
      },
    );
  }

  Stream<List<MentionInboxItem>> _resolveMentionsStream() {
    if (widget.mentionsStream != null) return widget.mentionsStream!;
    return DBService.instance
        .streamUnreadMentions(
          firmId: widget.firm.firmId,
          uid: widget.uid,
          limit: 5,
        )
        .map((snap) => snap.docs
            .map((d) => MentionInboxItem.fromFirestore(d))
            .where((m) => !m.read)
            .toList());
  }

  Future<void> _loadAwaitingPolls() async {
    if (mounted && _awaitingPolls.isEmpty) {
      setState(() => _isLoadingPolls = true);
    }
    try {
      final polls = widget.awaitingPollsLoader != null
          ? await widget.awaitingPollsLoader!()
          : await DBService.instance.fetchAwaitingPolls(
              firmId: widget.firm.firmId,
              uid: widget.uid,
              departmentId: _myMembership?.departmentId,
              limit: 5,
            );
      if (mounted) {
        setState(() {
          _awaitingPolls = polls;
          _isLoadingPolls = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingPolls = false);
      }
    }
  }

  Future<void> _castQuickVote(AwaitingPollItem item, String optionId) async {
    if (_votingPollIds.contains(item.messageId)) return;
    setState(() => _votingPollIds.add(item.messageId));
    try {
      await DBService.instance.castPollVote(
        firmId: item.firmId,
        conversationId: item.conversationId,
        pollMessageId: item.messageId,
        uid: widget.uid,
        optionIds: [optionId],
      );
      if (mounted) {
        setState(() {
          _awaitingPolls = _awaitingPolls
              .where((p) => p.messageId != item.messageId)
              .toList();
          _votingPollIds.remove(item.messageId);
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _votingPollIds.remove(item.messageId));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not submit vote: $e')),
        );
      }
    }
  }

  void _openConversationChannel({
    required String conversationId,
    required String title,
    required String kind,
    String? departmentId,
  }) {
    final UnifiedChatKind chatKind;
    switch (kind) {
      case 'allStaff':
        chatKind = UnifiedChatKind.allStaff;
        break;
      case 'department':
        chatKind = UnifiedChatKind.department;
        break;
      case 'project':
        chatKind = UnifiedChatKind.project;
        break;
      default:
        chatKind = UnifiedChatKind.general;
    }

    if (widget.onOpenChat != null) {
      widget.onOpenChat!(
        ActiveChatSelection(
          kind: chatKind,
          conversationId: conversationId,
          title: title,
          subtitle: 'Channel',
          departmentId: departmentId,
        ),
      );
      return;
    }

    if (chatKind == UnifiedChatKind.general) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => FirmChatScreen(
            firmId: widget.firm.firmId,
            uid: widget.uid,
            name: widget.userName,
          ),
        ),
      );
      return;
    }

    final ChannelType channelType;
    switch (chatKind) {
      case UnifiedChatKind.allStaff:
        channelType = ChannelType.allStaff;
        break;
      case UnifiedChatKind.project:
        channelType = ChannelType.project;
        break;
      default:
        channelType = ChannelType.department;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChannelChatScreen(
          channelType: channelType,
          firmId: widget.firm.firmId,
          conversationId: conversationId,
          title: title,
          uid: widget.uid,
          userName: widget.userName,
          departmentId: departmentId,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _memberSub?.cancel();
    _mentionsSub?.cancel();
    UrgentNoticeNotifierService.instance.stopListening();
    super.dispose();
  }

  void _openNoticeDetail(NoticeModel notice) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => NoticeDetailScreen(
          notice: notice,
          firm: widget.firm,
          currentUid: widget.uid,
          currentUserName: widget.userName,
          currentUserRole: _myMembership?.role.name ?? 'employee',
          userDepartmentId: _myMembership?.departmentId,
        ),
      ),
    );
  }

  String _getGreeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }

  bool get _canPublish {
    if (_myMembership == null) return false;
    return _myMembership!.canPublishNotices;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final primaryColor = tokens.primary;

    final isAdminOrLead = _myMembership != null &&
        (_myMembership!.isAdmin || _myMembership!.isLead);

    Widget scrollBody = RefreshIndicator(
      color: primaryColor,
      backgroundColor: tokens.surface,
      onRefresh: () async {
        setState(() => _feedRefreshSeed++);
        await _loadAwaitingPolls();
      },
      child: CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.isWideLayout ? 28 : 16,
              vertical: widget.isWideLayout ? 18 : 12,
            ),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                _buildGreetingCard(tokens),
                const SizedBox(height: 16),
                if (!_membershipResolved) ...[
                  _buildMentionsSection(tokens),
                  const SizedBox(height: 16),
                  _buildAwaitingPollsSection(tokens),
                  const SizedBox(height: 16),
                  const NoticeSkeletonCard(),
                  const SizedBox(height: 12),
                  const NoticeSkeletonCard(),
                  const SizedBox(height: 12),
                  const NoticeSkeletonCard(),
                ] else
                  NoticesFeedView(
                    key: ValueKey(_feedRefreshSeed),
                    firm: widget.firm,
                    uid: widget.uid,
                    userName: widget.userName,
                    userRole: _myMembership?.role.name ?? 'employee',
                    departmentId: _myMembership?.departmentId,
                    isAdminOrLead: isAdminOrLead,
                    embedded: true,
                    splitPinnedUrgent: true,
                    noticesStreamFactory: widget.noticesStreamFactory,
                    userStateStream: widget.noticeUserStateStream,
                    onOpenNotice: _openNoticeDetail,
                    onDiscussNotice: (notice) {
                      DiscussNoticeSheet.show(
                        context,
                        firm: widget.firm,
                        notice: notice,
                        currentUid: widget.uid,
                        currentUserName: widget.userName,
                        currentUserRole: _myMembership?.role.name ?? 'employee',
                        userDepartmentId: _myMembership?.departmentId,
                        onOpenInlineChat: widget.onOpenChat,
                      );
                    },
                    aboveFeedBuilder: (ctx, pinnedOrUrgent, userState, unreadCount) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_shouldShowFirstWeekChecklist(
                            userState: userState,
                            unreadCount: unreadCount,
                          )) ...[
                            _buildFirstWeekChecklist(
                              tokens: tokens,
                              userState: userState,
                              unreadCount: unreadCount,
                            ),
                            const SizedBox(height: 16),
                          ],
                          if (pinnedOrUrgent.isNotEmpty) ...[
                            _buildPinnedUrgentSection(
                              tokens: tokens,
                              notices: pinnedOrUrgent,
                              userState: userState,
                              primaryColor: primaryColor,
                            ),
                            const SizedBox(height: 16),
                          ],
                          _buildMentionsSection(tokens),
                          const SizedBox(height: 16),
                          _buildAwaitingPollsSection(tokens),
                          const SizedBox(height: 18),
                        ],
                      );
                    },
                    feedSectionTitle: 'Latest notices',
                    feedSectionTrailing: TextButton(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => NoticesPage(
                              firm: widget.firm,
                              uid: widget.uid,
                              userName: widget.userName,
                              userRole: _myMembership?.role.name ?? 'employee',
                              departmentId: _myMembership?.departmentId,
                              isAdminOrLead: isAdminOrLead,
                            ),
                          ),
                        );
                      },
                      child: Text(
                        'View all',
                        style: TextStyle(
                          color: primaryColor,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 80),
              ]),
            ),
          ),
        ],
      ),
    );

    if (widget.isWideLayout) {
      scrollBody = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: scrollBody,
        ),
      );
    }

    return Scaffold(
      backgroundColor: tokens.canvas,
      appBar: AppBar(
        backgroundColor: tokens.surface,
        elevation: 0,
        titleSpacing: widget.isWideLayout ? 24 : 16,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: tokens.border),
        ),
        title: Row(
          children: [
            PcLogo(
              logo: widget.firm.logo,
              legacyUrl: widget.firm.logoUrl,
              firmName: widget.firm.name,
              width: 34,
              height: 34,
              borderRadius: 10,
              fallbackColor: primaryColor,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.firm.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tokens.textPrimary,
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    'Workspace Portal',
                    style: TextStyle(color: tokens.textMuted, fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.search_rounded, color: tokens.textSecondary),
            tooltip: 'Search colleagues',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const UserSearchPage()),
              );
            },
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: _canPublish
          ? FloatingActionButton.extended(
              backgroundColor: primaryColor,
              foregroundColor: tokens.onPrimary,
              elevation: 2,
              icon: const Icon(Icons.campaign_rounded, size: 20),
              label: const Text(
                'Post Notice',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
              ),
              onPressed: () async {
                final created = await Navigator.push<dynamic>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => NoticeComposerScreen(
                      firm: widget.firm,
                      currentUid: widget.uid,
                      currentUserName: widget.userName,
                      currentUserRole: _myMembership?.role.name ?? 'employee',
                      currentUserDepartmentId: _myMembership?.departmentId,
                      canTargetFirmWide: _myMembership?.isAdmin == true ||
                          (_myMembership?.isLead == true &&
                              widget.firm.leadsMayTargetBeyondOwnDepartment),
                    ),
                  ),
                );

                if (created != null && mounted) {
                  setState(() => _feedRefreshSeed++);
                }
              },
            )
          : null,
      body: scrollBody,
    );
  }

  Widget _buildGreetingCard(PcTokens tokens) {
    final firstName = widget.userName.split(' ').first;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_getGreeting()}, $firstName',
                  style: TextStyle(
                    color: tokens.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  widget.firm.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: tokens.textMuted,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          if (_myMembership != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: tokens.border),
              ),
              child: Text(
                _myMembership!.role.name.toUpperCase(),
                style: TextStyle(
                  color: tokens.textSecondary,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPinnedUrgentSection({
    required PcTokens tokens,
    required List<NoticeModel> notices,
    required NoticeUserState userState,
    required Color primaryColor,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.push_pin_rounded, color: tokens.primary, size: 17),
            const SizedBox(width: 7),
            Text(
              'Pinned & Urgent',
              style: TextStyle(
                color: tokens.textPrimary,
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.border),
              ),
              child: Text(
                '${notices.length}',
                style: TextStyle(
                  color: tokens.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (final notice in notices) ...[
          NoticeCard(
            notice: notice,
            isUnread: userState.isUnread(notice),
            primaryColor: primaryColor,
            onTap: () => _openNoticeDetail(notice),
            onDiscuss: () {
              DiscussNoticeSheet.show(
                context,
                firm: widget.firm,
                notice: notice,
                currentUid: widget.uid,
                currentUserName: widget.userName,
                currentUserRole: _myMembership?.role.name ?? 'employee',
                userDepartmentId: _myMembership?.departmentId,
                onOpenInlineChat: widget.onOpenChat,
              );
            },
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _buildMentionsSection(PcTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.alternate_email_rounded,
              color: tokens.textSecondary,
              size: 18,
            ),
            const SizedBox(width: 7),
            Text(
              'Mentions',
              style: TextStyle(
                color: tokens.textPrimary,
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const Spacer(),
            TextButton(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => MentionsScreen(
                      firmId: widget.firm.firmId,
                      uid: widget.uid,
                      userName: widget.userName,
                      onOpenChat: widget.onOpenChat,
                    ),
                  ),
                );
              },
              child: Text(
                'See all',
                style: TextStyle(
                  color: tokens.primary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (_unreadMentions.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: tokens.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tokens.border),
            ),
            child: Text(
              'No unread mentions right now.',
              style: TextStyle(color: tokens.textMuted, fontSize: 12.5),
            ),
          )
        else
          Column(
            children: _unreadMentions.take(3).map((item) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: tokens.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: tokens.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      DBService.instance.markMentionItemRead(
                        firmId: widget.firm.firmId,
                        uid: widget.uid,
                        messageId: item.messageId,
                      );
                      final convId = item.conversationId;
                      final kind = (convId == widget.firm.firmId ||
                              convId == 'general')
                          ? 'general'
                          : (convId == 'all_staff' ? 'allStaff' : 'department');
                      _openConversationChannel(
                        conversationId: convId,
                        title: convId == 'all_staff'
                            ? '#all-staff'
                            : (kind == 'general'
                                ? widget.firm.name
                                : 'Channel'),
                        kind: kind,
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: tokens.primary,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${item.senderName} mentioned you',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: tokens.textPrimary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  item.snippet,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: tokens.textSecondary,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: tokens.textMuted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
      ],
    );
  }

  Widget _buildAwaitingPollsSection(PcTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.poll_outlined, color: tokens.textSecondary, size: 18),
            const SizedBox(width: 7),
            Text(
              'Polls awaiting your vote',
              style: TextStyle(
                color: tokens.textPrimary,
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (_awaitingPolls.isNotEmpty) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: tokens.primarySoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${_awaitingPolls.length}',
                  style: TextStyle(
                    color: tokens.textPrimary,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        if (_isLoadingPolls)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: tokens.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tokens.border),
            ),
            child: Text(
              'Checking open polls...',
              style: TextStyle(color: tokens.textMuted, fontSize: 12.5),
            ),
          )
        else if (_awaitingPolls.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: tokens.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tokens.border),
            ),
            child: Text(
              'No open polls awaiting your vote.',
              style: TextStyle(color: tokens.textMuted, fontSize: 12.5),
            ),
          )
        else
          Column(
            children: _awaitingPolls.map((item) {
              final isVoting = _votingPollIds.contains(item.messageId);
              return Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: tokens.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.surfaceSubtle,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            item.channelTitle,
                            style: TextStyle(
                              color: tokens.textSecondary,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => _openConversationChannel(
                            conversationId: item.conversationId,
                            title: item.channelTitle,
                            kind: item.channelKind,
                            departmentId: item.departmentId,
                          ),
                          child: Text(
                            'Open chat',
                            style: TextStyle(
                              color: tokens.primary,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      item.poll.question,
                      style: TextStyle(
                        color: tokens.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: item.poll.options.map((opt) {
                        return ActionChip(
                          backgroundColor: tokens.surfaceSubtle,
                          side: BorderSide(color: tokens.border),
                          label: Text(
                            opt.text,
                            style: TextStyle(
                              color: tokens.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          onPressed: isVoting
                              ? null
                              : () => _castQuickVote(item, opt.id),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
      ],
    );
  }

  bool _isFirstWeekEligible() {
    final membership = _myMembership;
    if (membership == null) return false;
    return DateTime.now().difference(membership.joinedAt).inDays <= 7;
  }

  Set<String> _effectiveFirstWeekDone({
    required NoticeUserState userState,
    required int unreadCount,
  }) {
    final done = <String>{
      ...userState.firstWeekDone,
      ..._optimisticFirstWeekDone,
    };
    if (unreadCount == 0) {
      done.add('notices');
    }
    return done;
  }

  bool _shouldShowFirstWeekChecklist({
    required NoticeUserState userState,
    required int unreadCount,
  }) {
    if (!_isFirstWeekEligible()) return false;
    if (userState.firstWeekDismissed || _optimisticFirstWeekDismissed) {
      return false;
    }
    final done = _effectiveFirstWeekDone(
      userState: userState,
      unreadCount: unreadCount,
    );
    return done.length < 4;
  }

  void _completeFirstWeekStep(String stepKey) {
    if (mounted) {
      setState(() => _optimisticFirstWeekDone.add(stepKey));
    }
    if (widget.onFirstWeekStepDone != null) {
      widget.onFirstWeekStepDone!(stepKey);
      return;
    }
    NoticesService.instance.markFirstWeekStepDone(
      firmId: widget.firm.firmId,
      uid: widget.uid,
      stepKey: stepKey,
    );
  }

  void _dismissFirstWeekChecklist() {
    if (mounted) {
      setState(() => _optimisticFirstWeekDismissed = true);
    }
    if (widget.onDismissFirstWeek != null) {
      widget.onDismissFirstWeek!();
      return;
    }
    NoticesService.instance.dismissFirstWeekChecklist(
      firmId: widget.firm.firmId,
      uid: widget.uid,
    );
  }

  Widget _buildFirstWeekChecklist({
    required PcTokens tokens,
    required NoticeUserState userState,
    required int unreadCount,
  }) {
    final done = _effectiveFirstWeekDone(
      userState: userState,
      unreadCount: unreadCount,
    );

    final steps = <({
      String key,
      String title,
      String subtitle,
      IconData icon,
      VoidCallback onTap,
    })>[
      (
        key: 'notices',
        title: 'Review unread notices',
        subtitle: unreadCount == 0
            ? 'All current notices reviewed'
            : '$unreadCount unread ${unreadCount == 1 ? 'notice' : 'notices'} waiting',
        icon: Icons.mark_email_read_outlined,
        onTap: () {
          _completeFirstWeekStep('notices');
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => NoticesPage(
                firm: widget.firm,
                uid: widget.uid,
                userName: widget.userName,
                userRole: _myMembership?.role.name ?? 'employee',
                departmentId: _myMembership?.departmentId,
                isAdminOrLead: _myMembership?.isAdmin == true ||
                    _myMembership?.isLead == true,
              ),
            ),
          );
        },
      ),
      (
        key: 'directory',
        title: 'Browse Staff Directory',
        subtitle: 'Find teammates and departments',
        icon: Icons.people_outline_rounded,
        onTap: () {
          _completeFirstWeekStep('directory');
          widget.onNavigateToTab(2);
        },
      ),
      (
        key: 'chat',
        title: 'Say hello in team chat',
        subtitle: 'Open #general conversation',
        icon: Icons.chat_bubble_outline_rounded,
        onTap: () {
          _completeFirstWeekStep('chat');
          _openConversationChannel(
            conversationId: widget.firm.firmId,
            title: '#general',
            kind: 'general',
          );
        },
      ),
      (
        key: 'profile',
        title: 'Check your profile',
        subtitle: 'Verify your role, department & photo',
        icon: Icons.person_outline_rounded,
        onTap: () {
          _completeFirstWeekStep('profile');
          widget.onNavigateToTab(3);
        },
      ),
    ];

    final completedCount = steps.where((s) => done.contains(s.key)).length;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.primaryBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: tokens.primarySoft,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  Icons.rocket_launch_outlined,
                  size: 16,
                  color: tokens.primary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'First Week Checklist',
                      style: TextStyle(
                        color: tokens.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '$completedCount of ${steps.length} completed',
                      style: TextStyle(
                        color: tokens.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: _dismissFirstWeekChecklist,
                style: TextButton.styleFrom(
                  foregroundColor: tokens.textMuted,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                ),
                child: const Text('Dismiss', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...steps.map((step) {
            final isDone = done.contains(step.key);
            return InkWell(
              onTap: step.onTap,
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
                child: Row(
                  children: [
                    Icon(
                      isDone
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 19,
                      color: isDone ? tokens.online : tokens.textMuted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            step.title,
                            style: TextStyle(
                              color: isDone
                                  ? tokens.textMuted
                                  : tokens.textPrimary,
                              fontSize: 13.5,
                              fontWeight:
                                  isDone ? FontWeight.w500 : FontWeight.w600,
                              decoration: isDone
                                  ? TextDecoration.lineThrough
                                  : TextDecoration.none,
                            ),
                          ),
                          Text(
                            step.subtitle,
                            style: TextStyle(
                              color: tokens.textMuted,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      step.icon,
                      size: 16,
                      color: isDone ? tokens.textMuted : tokens.primary,
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}
