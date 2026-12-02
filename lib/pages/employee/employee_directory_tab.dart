import 'package:flutter/material.dart';
import '../../models/active_chat_selection.dart';
import '../../models/department.dart';
import '../../models/firm.dart';
import '../../services/db_service.dart';
import '../../theme/pc_tokens.dart';
import '../../widgets/chat/unified_chat_view.dart';
import '../../widgets/common/pc_avatar.dart';
import '../convo_page.dart';

class EmployeeDirectoryTab extends StatefulWidget {
  final String uid;
  final String userName;
  final String? userImage;
  final Firm firm;
  final bool isWideLayout;
  final bool isCompactInspector;
  final ValueChanged<ActiveChatSelection>? onOpenDirectChat;
  final Stream<List<Department>>? departmentsStream;
  final Stream<List<Map<String, dynamic>>>? membersStream;

  const EmployeeDirectoryTab({
    super.key,
    required this.uid,
    required this.userName,
    this.userImage,
    required this.firm,
    this.isWideLayout = false,
    this.isCompactInspector = false,
    this.onOpenDirectChat,
    this.departmentsStream,
    this.membersStream,
  });

  @override
  State<EmployeeDirectoryTab> createState() => _EmployeeDirectoryTabState();
}

class _EmployeeDirectoryTabState extends State<EmployeeDirectoryTab> {
  static const String _unassignedFilter = '__unassigned__';

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String? _selectedDepartmentId;
  String? _loadingUid;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      setState(() {
        _searchQuery = _searchController.text.trim().toLowerCase();
      });
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _formatRoleLabel(String role) {
    switch (role.toLowerCase()) {
      case 'lead':
        return 'Team Lead';
      case 'admin':
      case 'super_admin':
        return 'Firm Admin';
      default:
        return 'Employee';
    }
  }

  DateTime? _parseLastSeen(Map<String, dynamic> colleague) {
    final dynamic raw = colleague['lastSeenAt'] ?? colleague['lastSeen'];
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    if (raw is String) return DateTime.tryParse(raw);
    try {
      // Handle Firestore Timestamp without importing cloud_firestore.
      return (raw as dynamic).toDate() as DateTime?;
    } catch (_) {
      return null;
    }
  }

  Widget _buildDepartmentChip({
    required PcTokens tokens,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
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
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? tokens.onPrimary : tokens.textSecondary,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showColleagueProfileSheet({
    required BuildContext context,
    required Map<String, dynamic> colleague,
    required String? departmentName,
    required PcTokens tokens,
  }) {
    final String name = colleague['name'] as String? ?? 'Colleague';
    final String role = colleague['role'] as String? ?? 'employee';
    final String roleLabel = _formatRoleLabel(role);
    final String email = (colleague['email'] as String? ?? '').trim();
    final String avatarUrl =
        colleague['avatarUrl'] as String? ?? colleague['image'] as String? ?? '';
    final String deptDisplay =
        (departmentName != null && departmentName.isNotEmpty)
            ? departmentName
            : 'None (Unassigned)';
    final DateTime? lastSeen = _parseLastSeen(colleague);
    final bool isOnline = lastSeen != null &&
        DateTime.now().difference(lastSeen).abs().inMinutes <= 5;

    MediaRef? colAvatar;
    if (colleague['avatar'] is Map) {
      colAvatar = MediaRef.fromMap(
        Map<String, dynamic>.from(colleague['avatar'] as Map),
      );
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: tokens.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: tokens.borderStrong,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        PcAvatar(
                          avatar: colAvatar,
                          legacyUrl: avatarUrl,
                          name: name,
                          radius: 28,
                          backgroundColor: tokens.primarySoft,
                          foregroundColor: tokens.textPrimary,
                        ),
                        if (lastSeen != null)
                          Positioned(
                            right: -1,
                            bottom: -1,
                            child: Container(
                              padding: const EdgeInsets.all(2),
                              decoration: BoxDecoration(
                                color: tokens.surface,
                                shape: BoxShape.circle,
                              ),
                              child: CircleAvatar(
                                radius: 5.5,
                                backgroundColor:
                                    isOnline ? tokens.online : tokens.textMuted,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            style: TextStyle(
                              color: tokens.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.surfaceSubtle,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: tokens.border),
                            ),
                            child: Text(
                              roleLabel,
                              style: TextStyle(
                                color: tokens.textSecondary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Divider(height: 1, color: tokens.border),
                const SizedBox(height: 14),
                _buildSheetDetailRow(tokens, 'Role', roleLabel),
                const SizedBox(height: 10),
                _buildSheetDetailRow(tokens, 'Department', deptDisplay),
                const SizedBox(height: 10),
                _buildSheetDetailRow(
                  tokens,
                  'Email',
                  email.isNotEmpty ? email : 'Not provided',
                ),
                const SizedBox(height: 20),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.primary,
                    foregroundColor: tokens.onPrimary,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
                  label: const Text(
                    'Message',
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                  ),
                  onPressed: () {
                    Navigator.pop(sheetCtx);
                    _startDirectChat(colleague);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSheetDetailRow(PcTokens tokens, String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(color: tokens.textMuted, fontSize: 13),
        ),
        const SizedBox(width: 16),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: TextStyle(
              color: tokens.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _startDirectChat(Map<String, dynamic> colleague) async {
    final otherUid = colleague['uid'] as String? ?? '';
    final otherName = colleague['name'] as String? ?? 'Colleague';
    final otherImage =
        colleague['avatarUrl'] as String? ?? colleague['image'] as String? ?? '';

    if (otherUid.isEmpty) return;

    setState(() => _loadingUid = otherUid);

    try {
      final conversationId = await DBService.instance.createConversation(
        currentUid: widget.uid,
        otherUid: otherUid,
        currentUserName: widget.userName,
        currentUserImage: widget.userImage ?? '',
        otherUserName: otherName,
        otherUserImage: otherImage,
      );

      if (!mounted) return;

      if (widget.onOpenDirectChat != null) {
        widget.onOpenDirectChat!(
          ActiveChatSelection(
            kind: UnifiedChatKind.direct,
            conversationId: conversationId,
            title: otherName,
            otherUserId: otherUid,
            otherUserImage: otherImage,
          ),
        );
        return;
      }

      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ChatPage(
            conversationId: conversationId,
            otherUserId: otherUid,
            otherUserName: otherName,
            otherUserImage: otherImage,
            firmId: widget.firm.firmId,
            firm: widget.firm,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not start conversation: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _loadingUid = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final primaryColor = tokens.primary;
    final bgColor = widget.isCompactInspector ? tokens.sidebarBg : tokens.canvas;

    Widget content = Column(
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: widget.isCompactInspector ? 12 : 16,
            vertical: 12,
          ),
          child: TextField(
            controller: _searchController,
            style: TextStyle(color: tokens.textPrimary, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Search colleagues by name or role...',
              hintStyle: TextStyle(color: tokens.textMuted, fontSize: 13.5),
              prefixIcon: Icon(
                Icons.search_rounded,
                color: tokens.textMuted,
                size: 20,
              ),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: Icon(
                        Icons.clear_rounded,
                        color: tokens.textMuted,
                        size: 18,
                      ),
                      onPressed: () => _searchController.clear(),
                    )
                  : null,
              filled: true,
              fillColor: tokens.surface,
              contentPadding: const EdgeInsets.symmetric(vertical: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: tokens.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: tokens.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: primaryColor, width: 1.5),
              ),
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<List<Department>>(
            stream: widget.departmentsStream ??
                DBService.instance.streamDepartments(widget.firm.firmId),
            builder: (context, deptSnapshot) {
              final departments = (deptSnapshot.data ?? [])
                  .where((d) => d.isActive)
                  .toList()
                ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
              final Map<String, String> deptNamesById = {
                for (final d in departments) d.deptId: d.name,
              };

              return StreamBuilder<List<Map<String, dynamic>>>(
                stream: widget.membersStream ??
                    DBService.instance.streamFirmMembers(widget.firm.firmId),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return Center(
                      child: CircularProgressIndicator(color: primaryColor),
                    );
                  }

                  final allMembers = (snapshot.data ?? [])
                      .where((m) => m['uid'] != widget.uid)
                      .toList();
                  final bool hasUnassigned = allMembers.any((m) {
                    final dId = m['departmentId'] as String?;
                    return dId == null || dId.isEmpty;
                  });

                  var members = allMembers;
                  if (_selectedDepartmentId == _unassignedFilter) {
                    members = members.where((m) {
                      final dId = m['departmentId'] as String?;
                      return dId == null || dId.isEmpty;
                    }).toList();
                  } else if (_selectedDepartmentId != null) {
                    members = members
                        .where((m) => m['departmentId'] == _selectedDepartmentId)
                        .toList();
                  }

                  if (_searchQuery.isNotEmpty) {
                    members = members.where((m) {
                      final name = (m['name'] as String? ?? '').toLowerCase();
                      final role = (m['role'] as String? ?? '').toLowerCase();
                      final title =
                          (m['jobTitle'] as String? ?? '').toLowerCase();
                      final deptName =
                          (deptNamesById[m['departmentId']] ?? '')
                              .toLowerCase();
                      return name.contains(_searchQuery) ||
                          role.contains(_searchQuery) ||
                          title.contains(_searchQuery) ||
                          deptName.contains(_searchQuery);
                    }).toList();
                  }

                  return Column(
                    children: [
                      if (departments.isNotEmpty || hasUnassigned)
                        SizedBox(
                          height: 40,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            padding: EdgeInsets.symmetric(
                              horizontal: widget.isCompactInspector ? 12 : 16,
                              vertical: 4,
                            ),
                            children: [
                              _buildDepartmentChip(
                                tokens: tokens,
                                label: 'All',
                                selected: _selectedDepartmentId == null,
                                onTap: () =>
                                    setState(() => _selectedDepartmentId = null),
                              ),
                              for (final dept in departments)
                                _buildDepartmentChip(
                                  tokens: tokens,
                                  label: dept.name,
                                  selected:
                                      _selectedDepartmentId == dept.deptId,
                                  onTap: () => setState(() {
                                    _selectedDepartmentId =
                                        _selectedDepartmentId == dept.deptId
                                            ? null
                                            : dept.deptId;
                                  }),
                                ),
                              if (hasUnassigned)
                                _buildDepartmentChip(
                                  tokens: tokens,
                                  label: 'Unassigned',
                                  selected: _selectedDepartmentId ==
                                      _unassignedFilter,
                                  onTap: () => setState(() {
                                    _selectedDepartmentId =
                                        _selectedDepartmentId ==
                                                _unassignedFilter
                                            ? null
                                            : _unassignedFilter;
                                  }),
                                ),
                            ],
                          ),
                        ),
                      Expanded(
                        child: members.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(32),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.person_search_rounded,
                                        size: 46,
                                        color: tokens.textMuted,
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        _searchQuery.isNotEmpty
                                            ? 'No colleagues found matching "$_searchQuery".'
                                            : (_selectedDepartmentId != null
                                                ? 'No colleagues in this department.'
                                                : 'No other colleagues registered in this firm yet.'),
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: tokens.textMuted,
                                          fontSize: 13.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : ListView.builder(
                                padding: EdgeInsets.symmetric(
                                  horizontal:
                                      widget.isCompactInspector ? 12 : 16,
                                  vertical: 6,
                                ),
                                itemCount: members.length,
                                itemBuilder: (context, index) {
                                  final colleague = members[index];
                                  final String name =
                                      colleague['name'] as String? ??
                                          'Colleague';
                                  final String role =
                                      colleague['role'] as String? ??
                                          'employee';
                                  final String jobTitle =
                                      colleague['jobTitle'] as String? ??
                                          _formatRoleLabel(role);
                                  final String avatarUrl =
                                      colleague['avatarUrl'] as String? ??
                                          colleague['image'] as String? ??
                                          '';
                                  final String colUid =
                                      colleague['uid'] as String? ?? '';
                                  final bool isStarting =
                                      _loadingUid == colUid;
                                  final String? deptId =
                                      colleague['departmentId'] as String?;
                                  final String? deptName = deptId != null
                                      ? deptNamesById[deptId]
                                      : null;
                                  final DateTime? lastSeen =
                                      _parseLastSeen(colleague);
                                  final bool isOnline = lastSeen != null &&
                                      DateTime.now()
                                              .difference(lastSeen)
                                              .abs()
                                              .inMinutes <=
                                          5;

                                  MediaRef? colAvatar;
                                  if (colleague['avatar'] is Map) {
                                    colAvatar = MediaRef.fromMap(
                                      Map<String, dynamic>.from(
                                        colleague['avatar'] as Map,
                                      ),
                                    );
                                  }

                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: Material(
                                      color: tokens.surface,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        side: BorderSide(color: tokens.border),
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        onTap: () =>
                                            _showColleagueProfileSheet(
                                          context: context,
                                          colleague: colleague,
                                          departmentName: deptName,
                                          tokens: tokens,
                                        ),
                                        child: Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal:
                                                widget.isCompactInspector
                                                    ? 10
                                                    : 14,
                                            vertical: 11,
                                          ),
                                          child: Row(
                                            children: [
                                              Stack(
                                                clipBehavior: Clip.none,
                                                children: [
                                                  PcAvatar(
                                                    avatar: colAvatar,
                                                    legacyUrl: avatarUrl,
                                                    name: name,
                                                    radius: widget
                                                            .isCompactInspector
                                                        ? 18
                                                        : 21,
                                                    backgroundColor:
                                                        tokens.primarySoft,
                                                    foregroundColor:
                                                        tokens.textPrimary,
                                                  ),
                                                  if (lastSeen != null)
                                                    Positioned(
                                                      right: -1,
                                                      bottom: -1,
                                                      child: Container(
                                                        padding:
                                                            const EdgeInsets
                                                                .all(1.5),
                                                        decoration:
                                                            BoxDecoration(
                                                          color: tokens.surface,
                                                          shape:
                                                              BoxShape.circle,
                                                        ),
                                                        child: CircleAvatar(
                                                          radius: 4.5,
                                                          backgroundColor:
                                                              isOnline
                                                                  ? tokens
                                                                      .online
                                                                  : tokens
                                                                      .textMuted,
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                              const SizedBox(width: 12),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Row(
                                                      children: [
                                                        Flexible(
                                                          child: Text(
                                                            name,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style: TextStyle(
                                                              color: tokens
                                                                  .textPrimary,
                                                              fontSize: widget
                                                                      .isCompactInspector
                                                                  ? 13.5
                                                                  : 14.5,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600,
                                                            ),
                                                          ),
                                                        ),
                                                        if (role == 'lead') ...[
                                                          const SizedBox(
                                                              width: 6),
                                                          Container(
                                                            padding:
                                                                const EdgeInsets
                                                                    .symmetric(
                                                              horizontal: 6,
                                                              vertical: 1.5,
                                                            ),
                                                            decoration:
                                                                BoxDecoration(
                                                              color: tokens
                                                                  .surfaceSubtle,
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          5),
                                                              border:
                                                                  Border.all(
                                                                color: tokens
                                                                    .border,
                                                              ),
                                                            ),
                                                            child: Text(
                                                              'LEAD',
                                                              style: TextStyle(
                                                                color: tokens
                                                                    .textPrimary,
                                                                fontSize: 8.5,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w800,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                        if (role == 'admin' ||
                                                            role ==
                                                                'super_admin') ...[
                                                          const SizedBox(
                                                              width: 6),
                                                          Container(
                                                            padding:
                                                                const EdgeInsets
                                                                    .symmetric(
                                                              horizontal: 6,
                                                              vertical: 1.5,
                                                            ),
                                                            decoration:
                                                                BoxDecoration(
                                                              color: tokens
                                                                  .warningSoft,
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          5),
                                                            ),
                                                            child: Text(
                                                              'ADMIN',
                                                              style: TextStyle(
                                                                color: tokens
                                                                    .warningAccent,
                                                                fontSize: 8.5,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w800,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                      ],
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Row(
                                                      children: [
                                                        Flexible(
                                                          child: Text(
                                                            deptName != null &&
                                                                    deptName
                                                                        .isNotEmpty
                                                                ? '$jobTitle • $deptName'
                                                                : jobTitle,
                                                            style: TextStyle(
                                                              color: tokens
                                                                  .textSecondary,
                                                              fontSize: 12,
                                                            ),
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(width: 4),
                                              IconButton(
                                                tooltip: 'Message $name',
                                                icon: isStarting
                                                    ? SizedBox(
                                                        width: 16,
                                                        height: 16,
                                                        child:
                                                            CircularProgressIndicator(
                                                          strokeWidth: 2,
                                                          color: primaryColor,
                                                        ),
                                                      )
                                                    : Icon(
                                                        Icons
                                                            .chat_bubble_outline_rounded,
                                                        size: 19,
                                                        color:
                                                            tokens.textSecondary,
                                                      ),
                                                onPressed: isStarting
                                                    ? null
                                                    : () => _startDirectChat(
                                                        colleague),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ],
    );

    if (widget.isWideLayout && !widget.isCompactInspector) {
      content = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: content,
        ),
      );
    }

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        backgroundColor: widget.isCompactInspector ? tokens.sidebarBg : tokens.surface,
        elevation: 0,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: tokens.border),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Staff Directory',
              style: TextStyle(
                color: tokens.textPrimary,
                fontSize: widget.isCompactInspector ? 15.5 : 19,
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              widget.firm.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: tokens.textMuted, fontSize: 11.5),
            ),
          ],
        ),
      ),
      body: content,
    );
  }
}
