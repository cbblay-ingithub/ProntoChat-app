import 'dart:async';
import 'package:flutter/material.dart';
import '../../models/firm.dart';
import '../../models/notice_model.dart';
import '../../screens/notices/notice_detail_screen.dart';
import '../../services/notices_service.dart';
import '../../theme/pc_tokens.dart';
import 'discuss_notice_sheet.dart';
import 'notice_card.dart';

/// Drives the Notices page exclusively from a single mutually-exclusive state.
enum NoticesViewState {
  loading,
  error,
  emptyNever,
  emptyCaughtUp,
  emptyFiltered,
  data,
}

enum NoticeFilter {
  all,
  unread,
  urgent,
  department,
}

extension NoticeFilterLabel on NoticeFilter {
  String get label {
    switch (this) {
      case NoticeFilter.all:
        return 'All';
      case NoticeFilter.unread:
        return 'Unread';
      case NoticeFilter.urgent:
        return 'Urgent';
      case NoticeFilter.department:
        return 'My department';
    }
  }
}

class NoticeGroupSection {
  final String title;
  final List<NoticeModel> notices;

  const NoticeGroupSection({
    required this.title,
    required this.notices,
  });
}

/// Resolves exactly one [NoticesViewState] from the feed inputs.
/// Published notices remain visible even when all items are read (`unreadCount == 0`);
/// the UI surfaces a compact non-blocking caught-up indicator alongside the feed.
NoticesViewState resolveNoticesViewState({
  required bool isLoading,
  required bool hasError,
  required List<NoticeModel> audienceNotices,
  required List<NoticeModel> filteredNotices,
  required NoticeFilter activeFilter,
  required int unreadCount,
  required bool showPastNotices,
}) {
  if (hasError) return NoticesViewState.error;
  if (isLoading) return NoticesViewState.loading;
  if (audienceNotices.isEmpty) return NoticesViewState.emptyNever;
  if (activeFilter != NoticeFilter.all && filteredNotices.isEmpty) {
    return NoticesViewState.emptyFiltered;
  }
  return NoticesViewState.data;
}

/// Filters notices according to [filter], user read state, and user department.
List<NoticeModel> applyNoticeFilter({
  required List<NoticeModel> notices,
  required NoticeFilter filter,
  required NoticeUserState userState,
  String? departmentId,
}) {
  switch (filter) {
    case NoticeFilter.all:
      return notices;
    case NoticeFilter.unread:
      return notices.where(userState.isUnread).toList();
    case NoticeFilter.urgent:
      return notices
          .where((n) => n.priority == NoticePriority.urgent || n.isUrgent)
          .toList();
    case NoticeFilter.department:
      if (departmentId == null || departmentId.isEmpty) {
        return const [];
      }
      final deptKey = 'dept:$departmentId';
      return notices.where((n) => n.audienceKeys.contains(deptKey)).toList();
  }
}

/// Groups [notices] into Pinned/Urgent first, then Today / Yesterday / This week / Earlier.
List<NoticeGroupSection> groupNoticesForFeed(
  List<NoticeModel> notices, {
  DateTime? now,
}) {
  final reference = (now ?? DateTime.now()).toLocal();
  final todayStart = DateTime(reference.year, reference.month, reference.day);
  final yesterdayStart = todayStart.subtract(const Duration(days: 1));
  final weekStart = todayStart.subtract(const Duration(days: 6));

  final pinnedOrUrgent = <NoticeModel>[];
  final today = <NoticeModel>[];
  final yesterday = <NoticeModel>[];
  final thisWeek = <NoticeModel>[];
  final earlier = <NoticeModel>[];

  for (final n in notices) {
    if (n.pinned || n.isUrgent || n.priority == NoticePriority.urgent) {
      pinnedOrUrgent.add(n);
      continue;
    }
    final local = n.createdAt.toLocal();
    final day = DateTime(local.year, local.month, local.day);
    if (!day.isBefore(todayStart)) {
      today.add(n);
    } else if (!day.isBefore(yesterdayStart)) {
      yesterday.add(n);
    } else if (!day.isBefore(weekStart)) {
      thisWeek.add(n);
    } else {
      earlier.add(n);
    }
  }

  pinnedOrUrgent.sort(NoticesService.compareNoticesPinnedFirst);
  today.sort(NoticesService.compareNoticesPinnedFirst);
  yesterday.sort(NoticesService.compareNoticesPinnedFirst);
  thisWeek.sort(NoticesService.compareNoticesPinnedFirst);
  earlier.sort(NoticesService.compareNoticesPinnedFirst);

  return [
    if (pinnedOrUrgent.isNotEmpty)
      NoticeGroupSection(title: 'Pinned & Urgent', notices: pinnedOrUrgent),
    if (today.isNotEmpty) NoticeGroupSection(title: 'Today', notices: today),
    if (yesterday.isNotEmpty)
      NoticeGroupSection(title: 'Yesterday', notices: yesterday),
    if (thisWeek.isNotEmpty)
      NoticeGroupSection(title: 'This week', notices: thisWeek),
    if (earlier.isNotEmpty)
      NoticeGroupSection(title: 'Earlier', notices: earlier),
  ];
}

typedef NoticesStreamFactory = Stream<NoticeFeedSnapshot> Function(int limit);

typedef NoticesSlotBuilder = Widget Function(
  BuildContext context,
  List<NoticeModel> pinnedOrUrgent,
  NoticeUserState userState,
  int unreadCount,
);

/// Single-listener, audience-isolated Notices feed driven by [NoticesViewState].
class NoticesFeedView extends StatefulWidget {
  final Firm firm;
  final String uid;
  final String userName;
  final String userRole;
  final String? departmentId;
  final bool isAdminOrLead;
  final bool embedded;
  final bool splitPinnedUrgent;
  final Duration loadTimeout;
  final NoticesStreamFactory? noticesStreamFactory;
  final Stream<NoticeUserState>? userStateStream;
  final ValueChanged<NoticeModel>? onOpenNotice;
  final ValueChanged<NoticeModel>? onDiscussNotice;
  final NoticesSlotBuilder? aboveFeedBuilder;
  final String? feedSectionTitle;
  final Widget? feedSectionTrailing;

  const NoticesFeedView({
    super.key,
    required this.firm,
    required this.uid,
    required this.userName,
    required this.userRole,
    this.departmentId,
    this.isAdminOrLead = false,
    this.embedded = false,
    this.splitPinnedUrgent = false,
    this.loadTimeout = const Duration(seconds: 15),
    this.noticesStreamFactory,
    this.userStateStream,
    this.onOpenNotice,
    this.onDiscussNotice,
    this.aboveFeedBuilder,
    this.feedSectionTitle,
    this.feedSectionTrailing,
  });

  @override
  State<NoticesFeedView> createState() => _NoticesFeedViewState();
}

class _NoticesFeedViewState extends State<NoticesFeedView> {
  static const int _pageSize = 10;

  int _pageLimit = _pageSize;
  NoticeFilter _activeFilter = NoticeFilter.all;
  bool _showPastNotices = false;

  bool _isLoading = true;
  bool _hasError = false;
  String? _errorDetail;
  bool _isFromCache = false;
  bool _hasRawMore = false;
  DateTime? _lastUpdatedAt;
  List<NoticeModel> _notices = const [];
  NoticeUserState _userState = NoticeUserState.empty;

  StreamSubscription<NoticeFeedSnapshot>? _noticesSub;
  StreamSubscription<NoticeUserState>? _userStateSub;
  Timer? _timeoutTimer;

  @override
  void initState() {
    super.initState();
    _subscribeUserState();
    _subscribeNotices();
  }

  @override
  void didUpdateWidget(covariant NoticesFeedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.firm.firmId != widget.firm.firmId ||
        oldWidget.uid != widget.uid ||
        oldWidget.userStateStream != widget.userStateStream) {
      _subscribeUserState();
    }
    if (oldWidget.firm.firmId != widget.firm.firmId ||
        oldWidget.uid != widget.uid ||
        oldWidget.departmentId != widget.departmentId ||
        oldWidget.isAdminOrLead != widget.isAdminOrLead ||
        oldWidget.noticesStreamFactory != widget.noticesStreamFactory) {
      _pageLimit = _pageSize;
      _subscribeNotices();
    }
  }

  @override
  void dispose() {
    _timeoutTimer?.cancel();
    _noticesSub?.cancel();
    _userStateSub?.cancel();
    super.dispose();
  }

  void _subscribeUserState() {
    _userStateSub?.cancel();
    final stream = widget.userStateStream ??
        NoticesService.instance
            .streamNoticeUserState(widget.firm.firmId, widget.uid);
    _userStateSub = stream.listen(
      (state) {
        if (!mounted) return;
        setState(() => _userState = state);
      },
      onError: (_) {},
    );
  }

  void _subscribeNotices({bool showLoadingSpinner = true}) {
    _timeoutTimer?.cancel();
    _noticesSub?.cancel();

    if (showLoadingSpinner) {
      setState(() {
        _isLoading = true;
        _hasError = false;
        _errorDetail = null;
      });
    }

    _timeoutTimer = Timer(widget.loadTimeout, () {
      if (!mounted) return;
      if (_isLoading) {
        setState(() {
          _isLoading = false;
          _hasError = true;
          _errorDetail = 'Timed out waiting for notices. Please check your connection and try again.';
        });
      }
    });

    final stream = widget.noticesStreamFactory != null
        ? widget.noticesStreamFactory!(_pageLimit)
        : NoticesService.instance.streamAudienceNotices(
            firmId: widget.firm.firmId,
            uid: widget.uid,
            departmentId: widget.departmentId,
            limit: _pageLimit,
            isAdminOrLead: widget.isAdminOrLead,
          );

    _noticesSub = stream.listen(
      (snap) {
        _timeoutTimer?.cancel();
        if (!mounted) return;
        setState(() {
          _notices = snap.notices
              .where((n) => n.isVisibleTo(
                    uid: widget.uid,
                    departmentId: widget.departmentId,
                    isAdminOrLead: widget.isAdminOrLead,
                  ))
              .toList();
          _isFromCache = snap.isFromCache;
          _hasRawMore = snap.hasRawMore;
          _lastUpdatedAt = snap.updatedAt;
          _isLoading = false;
          _hasError = false;
          _errorDetail = null;
        });
      },
      onError: (Object error, StackTrace _) {
        _timeoutTimer?.cancel();
        debugPrint('[NoticesFeedView] Notices stream error: $error');
        if (!mounted) return;
        final lower = error.toString().toLowerCase();
        final detail = lower.contains('failed-precondition')
            ? 'Notices query index is missing or still building. Please try again shortly.'
            : (lower.contains('permission-denied')
                ? 'Permission denied while reading notices. Ensure Firestore rules are deployed.'
                : 'Please check your connection and try again.');
        setState(() {
          _isLoading = false;
          _hasError = true;
          _errorDetail = detail;
        });
      },
    );
  }

  void _loadMore() {
    setState(() {
      _pageLimit += _pageSize;
    });
    _subscribeNotices(showLoadingSpinner: false);
  }

  void _openDetail(NoticeModel notice) {
    if (widget.onOpenNotice != null) {
      widget.onOpenNotice!(notice);
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => NoticeDetailScreen(
          notice: notice,
          firm: widget.firm,
          currentUid: widget.uid,
          currentUserName: widget.userName,
          currentUserRole: widget.userRole,
          userDepartmentId: widget.departmentId,
        ),
      ),
    );
  }

  String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final primaryColor = Theme.of(context).colorScheme.primary;

    final filtered = List<NoticeModel>.from(
      applyNoticeFilter(
        notices: _notices,
        filter: _activeFilter,
        userState: _userState,
        departmentId: widget.departmentId,
      ),
    )..sort(NoticesService.compareNoticesPinnedFirst);
    final unreadCount = _notices.where(_userState.isUnread).length;

    final viewState = resolveNoticesViewState(
      isLoading: _isLoading,
      hasError: _hasError,
      audienceNotices: _notices,
      filteredNotices: filtered,
      activeFilter: _activeFilter,
      unreadCount: unreadCount,
      showPastNotices: _showPastNotices,
    );

    final pinnedOrUrgent = _notices
        .where((n) =>
            n.pinned || n.isUrgent || n.priority == NoticePriority.urgent)
        .toList()
      ..sort(NoticesService.compareNoticesPinnedFirst);
    final bool excludeTopPinned = widget.splitPinnedUrgent &&
        _activeFilter == NoticeFilter.all &&
        pinnedOrUrgent.isNotEmpty;
    final List<NoticeModel> bodyNotices = excludeTopPinned
        ? filtered
            .where((n) =>
                !(n.pinned || n.isUrgent || n.priority == NoticePriority.urgent))
            .toList()
        : filtered;

    final Widget bodyContent = switch (viewState) {
      NoticesViewState.loading => Column(
          children: const [
            NoticeSkeletonCard(),
            SizedBox(height: 12),
            NoticeSkeletonCard(),
            SizedBox(height: 12),
            NoticeSkeletonCard(),
          ],
        ),
      NoticesViewState.error => _StateMessageCard(
          icon: Icons.cloud_off_rounded,
          title: 'Could not load notices',
          message: _errorDetail ?? 'Please check your connection and try again.',
          actionLabel: 'Retry',
          onAction: () => _subscribeNotices(),
          tokens: tokens,
        ),
      NoticesViewState.emptyNever => _StateMessageCard(
          icon: Icons.notifications_none_rounded,
          title: 'No notices yet',
          message: 'Company and department notices sent to you will appear here.',
          tokens: tokens,
        ),
      NoticesViewState.emptyCaughtUp => _StateMessageCard(
          icon: Icons.check_circle_outline_rounded,
          title: "You're all caught up",
          message: 'You have read all recent notices for your audience.',
          actionLabel: 'View past notices',
          onAction: () => setState(() => _showPastNotices = true),
          tokens: tokens,
        ),
      NoticesViewState.emptyFiltered => _StateMessageCard(
          icon: Icons.filter_alt_off_outlined,
          title: 'No matching notices',
          message: 'No notices match the selected filter.',
          actionLabel: 'Clear filters',
          onAction: () => setState(() => _activeFilter = NoticeFilter.all),
          tokens: tokens,
        ),
      NoticesViewState.data => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (unreadCount == 0 && _activeFilter == NoticeFilter.all)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.border),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle_outline_rounded,
                      size: 16,
                      color: primaryColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        "You're all caught up",
                        style: TextStyle(
                          color: tokens.textSecondary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (bodyNotices.isEmpty && excludeTopPinned)
              _StateMessageCard(
                icon: Icons.push_pin_outlined,
                title: 'All active notices are pinned above',
                message:
                    'Pinned and urgent notices are highlighted at the top of your feed.',
                tokens: tokens,
              )
            else
              _buildGroupedList(
                context: context,
                tokens: tokens,
                primaryColor: primaryColor,
                notices: bodyNotices,
              ),
          ],
        ),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_isFromCache &&
            viewState != NoticesViewState.loading &&
            viewState != NoticesViewState.error)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.border),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.cloud_off_rounded,
                  size: 14,
                  color: tokens.textSecondary,
                ),
                const SizedBox(width: 8),
                Text(
                  'Offline - last updated ${_formatTime(_lastUpdatedAt ?? DateTime.now())}',
                  style: TextStyle(
                    color: tokens.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        if (widget.aboveFeedBuilder != null)
          widget.aboveFeedBuilder!(
            context,
            pinnedOrUrgent,
            _userState,
            _notices.where(_userState.isUnread).length,
          ),
        if (widget.feedSectionTitle != null) ...[
          Row(
            children: [
              Icon(Icons.feed_outlined, color: tokens.textSecondary, size: 18),
              const SizedBox(width: 7),
              Text(
                widget.feedSectionTitle!,
                style: TextStyle(
                  color: tokens.textPrimary,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              ?widget.feedSectionTrailing,
            ],
          ),
          const SizedBox(height: 8),
        ],
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: NoticeFilter.values.map((filter) {
              final selected = _activeFilter == filter;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Material(
                  color: selected ? tokens.primary : tokens.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(
                      color: selected ? tokens.primary : tokens.border,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => setState(() => _activeFilter = filter),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 6,
                      ),
                      child: Text(
                        filter.label,
                        style: TextStyle(
                          color:
                              selected ? tokens.onPrimary : tokens.textSecondary,
                          fontSize: 12,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 14),
        bodyContent,
      ],
    );
  }

  Widget _buildGroupedList({
    required BuildContext context,
    required PcTokens tokens,
    required Color primaryColor,
    required List<NoticeModel> notices,
  }) {
    final sections = groupNoticesForFeed(notices);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final section in sections) ...[
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(
              section.title,
              style: TextStyle(
                color: tokens.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
          ),
          for (final notice in section.notices) ...[
            NoticeCard(
              notice: notice,
              isUnread: _userState.isUnread(notice),
              primaryColor: primaryColor,
              onTap: () => _openDetail(notice),
              onDiscuss: () {
                if (widget.onDiscussNotice != null) {
                  widget.onDiscussNotice!(notice);
                  return;
                }
                DiscussNoticeSheet.show(
                  context,
                  firm: widget.firm,
                  notice: notice,
                  currentUid: widget.uid,
                  currentUserName: widget.userName,
                  currentUserRole: widget.userRole,
                  userDepartmentId: widget.departmentId,
                );
              },
            ),
            const SizedBox(height: 12),
          ],
        ],
        if (_hasRawMore)
          Center(
            child: TextButton(
              onPressed: _loadMore,
              child: Text(
                'Load more notices',
                style: TextStyle(
                  color: tokens.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _StateMessageCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final PcTokens tokens;

  const _StateMessageCard({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    required this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 32, color: tokens.textMuted),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: tokens.textPrimary,
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: tokens.textSecondary,
              fontSize: 13,
              height: 1.4,
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 14),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: tokens.textPrimary,
                side: BorderSide(color: tokens.borderStrong),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: onAction,
              child: Text(
                actionLabel!,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
