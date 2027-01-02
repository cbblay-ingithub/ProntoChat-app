import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../../models/notice_model.dart';
import '../../models/project_report.dart';
import '../../services/api_service.dart';
import '../../services/db_service.dart';
import '../../services/notices_service.dart';
import '../../services/snackbar_service.dart';
import '../../theme/pc_tokens.dart';
import '../../utils/project_report_exporter.dart';

enum _DatePreset { today, last7Days, last14Days, allTime, custom }

enum _SheetView { config, draft, history }

/// Opens the Project Group Report generator, history & editable draft sheet.
Future<void> showProjectReportSheet({
  required BuildContext context,
  required String firmId,
  required String conversationId,
  required String projectName,
  String firmName = 'ProntoChat Workspace',
  String primaryColorHex = '#3B82F6',
  String authorName = 'Project Lead',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _ProjectReportSheet(
      firmId: firmId,
      conversationId: conversationId,
      projectName: projectName,
      firmName: firmName,
      primaryColorHex: primaryColorHex,
      authorName: authorName,
    ),
  );
}

/// Opens a read-only Project Report History modal for Firm Admins.
Future<void> showAdminProjectReportsDialog({
  required BuildContext context,
  required String firmId,
  required String projectId,
  required String projectName,
  required String firmName,
  required String primaryColorHex,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _ProjectReportSheet(
      firmId: firmId,
      conversationId: projectId,
      projectName: projectName,
      firmName: firmName,
      primaryColorHex: primaryColorHex,
      readOnlyAdminView: true,
    ),
  );
}

class _ProjectReportSheet extends StatefulWidget {
  final String firmId;
  final String conversationId;
  final String projectName;
  final String firmName;
  final String primaryColorHex;
  final String authorName;
  final bool readOnlyAdminView;

  const _ProjectReportSheet({
    required this.firmId,
    required this.conversationId,
    required this.projectName,
    required this.firmName,
    required this.primaryColorHex,
    this.authorName = 'Project Lead',
    this.readOnlyAdminView = false,
  });

  @override
  State<_ProjectReportSheet> createState() => _ProjectReportSheetState();
}

class _ProjectReportSheetState extends State<_ProjectReportSheet> {
  _SheetView _view = _SheetView.config;

  String _mode = 'progress'; // 'progress' | 'minutes'
  _DatePreset _preset = _DatePreset.last7Days;
  late DateTime _dateFrom;
  late DateTime _dateTo;
  bool _includePreviousReport = true;

  bool _isGenerating = false;
  bool _isSaving = false;
  String? _error;

  final TextEditingController _draftController = TextEditingController();
  String? _editingReportId;
  int _messageCount = 0;
  int _participantCount = 0;
  int _pollCount = 0;
  bool _lowActivity = false;
  bool _truncated = false;
  bool _usedPreviousReport = false;

  @override
  void initState() {
    super.initState();
    if (widget.readOnlyAdminView) {
      _view = _SheetView.history;
    }
    _applyPreset(_DatePreset.last7Days);
  }

  @override
  void dispose() {
    _draftController.dispose();
    super.dispose();
  }

  void _applyPreset(_DatePreset preset) {
    final now = DateTime.now();
    final endOfToday = DateTime(now.year, now.month, now.day, 23, 59, 59);
    late DateTime start;

    switch (preset) {
      case _DatePreset.today:
        start = DateTime(now.year, now.month, now.day, 0, 0, 0);
        break;
      case _DatePreset.last7Days:
        final d = now.subtract(const Duration(days: 6));
        start = DateTime(d.year, d.month, d.day, 0, 0, 0);
        break;
      case _DatePreset.last14Days:
        final d = now.subtract(const Duration(days: 13));
        start = DateTime(d.year, d.month, d.day, 0, 0, 0);
        break;
      case _DatePreset.allTime:
        final d = now.subtract(const Duration(days: 90));
        start = DateTime(d.year, d.month, d.day, 0, 0, 0);
        break;
      case _DatePreset.custom:
        start = _dateFrom;
        break;
    }

    setState(() {
      _preset = preset;
      if (preset != _DatePreset.custom) {
        _dateFrom = start;
        _dateTo = endOfToday;
      }
    });
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2023),
      lastDate: now,
      initialDateRange: DateTimeRange(
        start: _dateFrom.isAfter(now) ? now : _dateFrom,
        end: _dateTo.isAfter(now) ? now : _dateTo,
      ),
    );

    if (picked != null && mounted) {
      setState(() {
        _preset = _DatePreset.custom;
        _dateFrom = DateTime(
          picked.start.year,
          picked.start.month,
          picked.start.day,
          0,
          0,
          0,
        );
        _dateTo = DateTime(
          picked.end.year,
          picked.end.month,
          picked.end.day,
          23,
          59,
          59,
        );
      });
    }
  }

  String _formatDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  Future<void> _generate() async {
    setState(() {
      _isGenerating = true;
      _error = null;
    });

    final result = await ApiService.instance.generateProjectReport(
      firmId: widget.firmId,
      conversationId: widget.conversationId,
      mode: _mode,
      dateFrom: _dateFrom,
      dateTo: _dateTo,
      projectName: widget.projectName,
      includePreviousReport: _includePreviousReport,
    );

    if (!mounted) return;

    if (result['success'] == true && result['report'] is String) {
      _draftController.text = result['report'] as String;
      setState(() {
        _isGenerating = false;
        _view = _SheetView.draft;
        _editingReportId = null;
        _messageCount = (result['messageCount'] as num?)?.toInt() ?? 0;
        _participantCount = (result['participantCount'] as num?)?.toInt() ?? 0;
        _pollCount = (result['pollCount'] as num?)?.toInt() ?? 0;
        _lowActivity = result['lowActivity'] == true;
        _truncated = result['truncated'] == true;
        _usedPreviousReport = result['usedPreviousReport'] == true;
      });
    } else {
      setState(() {
        _isGenerating = false;
        _error = result['error'] as String? ??
            'Could not generate report. Please try again.';
      });
    }
  }

  Future<void> _saveDraft() async {
    final text = _draftController.text.trim();
    if (text.isEmpty || _isSaving) return;

    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return;

    setState(() => _isSaving = true);

    try {
      if (_editingReportId != null) {
        await DBService.instance.updateProjectReport(
          firmId: widget.firmId,
          projectId: widget.conversationId,
          reportId: _editingReportId!,
          content: text,
        );
        SnackbarService().showSnackbar('Saved report updated.');
      } else {
        final newId = await DBService.instance.saveProjectReport(
          firmId: widget.firmId,
          projectId: widget.conversationId,
          mode: _mode,
          content: text,
          dateFrom: _dateFrom,
          dateTo: _dateTo,
          messageCount: _messageCount,
          participantCount: _participantCount,
          pollCount: _pollCount,
          createdBy: uid,
        );
        _editingReportId = newId;
        SnackbarService().showSnackbar('Report saved to project history.');
      }
    } catch (e) {
      SnackbarService().showSnackbar('Could not save report: $e');
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  void _openSavedReport(ProjectReport report) {
    _draftController.text = report.content;
    setState(() {
      _view = _SheetView.draft;
      _editingReportId = report.reportId;
      _mode = report.mode;
      _dateFrom = report.dateFrom;
      _dateTo = report.dateTo;
      _messageCount = report.messageCount;
      _participantCount = report.participantCount;
      _pollCount = report.pollCount;
      _lowActivity = false;
      _truncated = false;
      _usedPreviousReport = false;
    });
  }

  Future<void> _deleteSavedReport(ProjectReport report) async {
    try {
      await DBService.instance.deleteProjectReport(
        firmId: widget.firmId,
        projectId: widget.conversationId,
        reportId: report.reportId,
      );
      if (_editingReportId == report.reportId) {
        _editingReportId = null;
      }
      SnackbarService().showSnackbar('Report deleted.');
    } catch (e) {
      SnackbarService().showSnackbar('Could not delete report: $e');
    }
  }

  Future<void> _copyDraft() async {
    final text = _draftController.text.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    SnackbarService().showSnackbar('Report copied to clipboard.');
  }

  Future<void> _shareBrandedHtml() async {
    final text = _draftController.text.trim();
    if (text.isEmpty) return;
    final modeLabel =
        _mode == 'minutes' ? 'Meeting Minutes' : 'Progress Report';
    final periodLabel = '${_formatDate(_dateFrom)} – ${_formatDate(_dateTo)}';
    try {
      await ProjectReportExporter.shareBrandedHtml(
        firmName: widget.firmName,
        primaryColorHex: widget.primaryColorHex,
        projectName: widget.projectName,
        modeLabel: modeLabel,
        periodLabel: periodLabel,
        markdownContent: text,
      );
    } catch (e) {
      SnackbarService().showSnackbar('Could not export HTML report: $e');
    }
  }

  Future<void> _publishAsNotice() async {
    final text = _draftController.text.trim();
    if (text.isEmpty) return;
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return;

    final modeLabel =
        _mode == 'minutes' ? 'Meeting Minutes' : 'Progress Report';
    final periodLabel = '${_formatDate(_dateFrom)} – ${_formatDate(_dateTo)}';
    final noticeTitle = '${widget.projectName} — $modeLabel ($periodLabel)';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Publish as Firm Notice?'),
        content: Text(
          'This will publish "$noticeTitle" to the firm-wide Notices feed for All Staff.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Publish'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    try {
      await NoticesService.instance.createNotice(
        firmId: widget.firmId,
        type: NoticeType.announcement,
        title: noticeTitle,
        body: text,
        audienceKeys: const ['all'],
        audienceNames: const ['All Staff'],
        authorId: uid,
        authorName: widget.authorName,
        authorLabel: 'Lead',
      );
      SnackbarService().showSnackbar('Report published to Firm Notices.');
    } catch (e) {
      SnackbarService().showSnackbar(
        'Could not publish notice: $e',
        isError: true,
      );
    }
  }

  Future<void> _shareDraft() async {
    final text = _draftController.text.trim();
    if (text.isEmpty) return;
    await Share.share(
      text,
      subject:
          '${widget.projectName} — ${_mode == 'minutes' ? 'Minutes' : 'Progress Report'}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.pcTokens;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.9;

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: 680),
      margin: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildHeader(tokens),
          Divider(height: 1, color: tokens.border),
          Flexible(
            child: switch (_view) {
              _SheetView.config => _buildConfigView(tokens),
              _SheetView.draft => _buildDraftView(tokens),
              _SheetView.history => _buildHistoryView(tokens),
            },
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(PcTokens tokens) {
    final title = switch (_view) {
      _SheetView.config => 'Generate Project Report',
      _SheetView.draft =>
        _editingReportId != null ? 'Saved Report' : 'Review & Edit Draft',
      _SheetView.history => 'Saved Report History',
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 12, 12),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: tokens.projectSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              _view == _SheetView.history
                  ? Icons.history_rounded
                  : Icons.summarize_outlined,
              color: tokens.projectAccent,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: tokens.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  widget.projectName,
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
          if (!widget.readOnlyAdminView && _view != _SheetView.history)
            TextButton.icon(
              onPressed: () => setState(() => _view = _SheetView.history),
              icon: const Icon(Icons.history_rounded, size: 16),
              label: const Text('History'),
            ),
          if (!widget.readOnlyAdminView && _view != _SheetView.config)
            TextButton.icon(
              onPressed: () => setState(() => _view = _SheetView.config),
              icon: const Icon(Icons.tune_rounded, size: 16),
              label: const Text('New'),
            ),
          if (widget.readOnlyAdminView && _view != _SheetView.history)
            TextButton.icon(
              onPressed: () => setState(() => _view = _SheetView.history),
              icon: const Icon(Icons.arrow_back_rounded, size: 16),
              label: const Text('Back'),
            ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: Icon(Icons.close_rounded, color: tokens.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildConfigView(PcTokens tokens) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Report Format',
            style: TextStyle(
              color: tokens.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _ModeCard(
                  title: 'Progress Report',
                  subtitle: 'Executive summary, state, blockers & next steps',
                  icon: Icons.trending_up_rounded,
                  selected: _mode == 'progress',
                  tokens: tokens,
                  onTap: () => setState(() => _mode = 'progress'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ModeCard(
                  title: 'Meeting Minutes',
                  subtitle: 'Topics, decisions, poll outcomes & action items',
                  icon: Icons.fact_check_outlined,
                  selected: _mode == 'minutes',
                  tokens: tokens,
                  onTap: () => setState(() => _mode = 'minutes'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Text(
            'Date Range',
            style: TextStyle(
              color: tokens.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Today'),
                selected: _preset == _DatePreset.today,
                onSelected: (_) => _applyPreset(_DatePreset.today),
              ),
              ChoiceChip(
                label: const Text('Last 7 Days'),
                selected: _preset == _DatePreset.last7Days,
                onSelected: (_) => _applyPreset(_DatePreset.last7Days),
              ),
              ChoiceChip(
                label: const Text('Last 14 Days'),
                selected: _preset == _DatePreset.last14Days,
                onSelected: (_) => _applyPreset(_DatePreset.last14Days),
              ),
              ChoiceChip(
                label: const Text('Wrap-Up (90d)'),
                selected: _preset == _DatePreset.allTime,
                onSelected: (_) => _applyPreset(_DatePreset.allTime),
              ),
              ActionChip(
                avatar: const Icon(Icons.date_range_rounded, size: 16),
                label: Text(
                  _preset == _DatePreset.custom
                      ? '${_formatDate(_dateFrom)} – ${_formatDate(_dateTo)}'
                      : 'Custom Range',
                ),
                onPressed: _pickCustomRange,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Selected period: ${_formatDate(_dateFrom)} to ${_formatDate(_dateTo)}',
            style: TextStyle(color: tokens.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 14),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: _includePreviousReport,
            activeTrackColor: tokens.projectAccent,
            title: Text(
              'Build on last saved report',
              style: TextStyle(
                color: tokens.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              'Carry forward unresolved blockers and project state if a prior report is saved.',
              style: TextStyle(color: tokens.textSecondary, fontSize: 11.5),
            ),
            onChanged: (val) => setState(() => _includePreviousReport = val),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: tokens.urgentBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.urgentBorder),
              ),
              child: Text(
                _error!,
                style: TextStyle(color: tokens.urgentText, fontSize: 12.5),
              ),
            ),
          ],
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            height: 46,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: tokens.projectAccent,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: _isGenerating ? null : _generate,
              icon: _isGenerating
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.auto_awesome_rounded, size: 18),
              label: Text(
                _isGenerating ? 'Analyzing discussions...' : 'Generate Draft',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDraftView(PcTokens tokens) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _StatChip(
                icon: Icons.chat_bubble_outline_rounded,
                label: '$_messageCount messages',
                tokens: tokens,
              ),
              _StatChip(
                icon: Icons.people_outline_rounded,
                label: '$_participantCount participants',
                tokens: tokens,
              ),
              if (_pollCount > 0)
                _StatChip(
                  icon: Icons.poll_outlined,
                  label: '$_pollCount polls',
                  tokens: tokens,
                ),
              if (_usedPreviousReport)
                _StatChip(
                  icon: Icons.link_rounded,
                  label: 'Built on prior report',
                  tokens: tokens,
                ),
            ],
          ),
          if (_lowActivity || _truncated) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.warningSoft,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _truncated
                    ? 'More than 250 messages matched this period; only the first 250 were included.'
                    : 'Low activity in this period — review and add any offline context before saving or sharing.',
                style: TextStyle(color: tokens.warningAccent, fontSize: 12),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Expanded(
            child: TextField(
              controller: _draftController,
              readOnly: widget.readOnlyAdminView,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: TextStyle(
                color: tokens.textPrimary,
                fontSize: 13.5,
                height: 1.45,
              ),
              decoration: InputDecoration(
                filled: true,
                fillColor: tokens.surfaceSubtle,
                contentPadding: const EdgeInsets.all(14),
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
                  borderSide: BorderSide(color: tokens.projectAccent, width: 1.5),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _copyDraft,
                icon: const Icon(Icons.copy_rounded, size: 17),
                label: const Text('Copy'),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                onSelected: (val) {
                  if (val == 'html') {
                    _shareBrandedHtml();
                  } else if (val == 'notice') {
                    _publishAsNotice();
                  } else {
                    _shareDraft();
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'html',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.description_outlined, size: 18),
                      title: Text('Branded HTML (Print / PDF)'),
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'text',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.share_rounded, size: 18),
                      title: Text('Share Plain Text'),
                    ),
                  ),
                  if (!widget.readOnlyAdminView)
                    const PopupMenuItem(
                      value: 'notice',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.campaign_outlined, size: 18),
                        title: Text('Publish as Firm Notice'),
                      ),
                    ),
                ],
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    border: Border.all(color: tokens.borderStrong),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.ios_share_rounded, size: 16, color: tokens.projectAccent),
                      const SizedBox(width: 6),
                      Text(
                        'Export',
                        style: TextStyle(
                          color: tokens.projectAccent,
                          fontWeight: FontWeight.w600,
                          fontSize: 13.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (!widget.readOnlyAdminView) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: tokens.projectAccent,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _isSaving ? null : _saveDraft,
                    icon: _isSaving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.bookmark_added_outlined, size: 17),
                    label: Text(
                      _editingReportId != null ? 'Update Saved' : 'Save Report',
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHistoryView(PcTokens tokens) {
    return StreamBuilder<List<ProjectReport>>(
      stream: DBService.instance.streamProjectReports(
        firmId: widget.firmId,
        projectId: widget.conversationId,
      ),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return Padding(
            padding: const EdgeInsets.all(32),
            child: Center(
              child: CircularProgressIndicator(color: tokens.projectAccent),
            ),
          );
        }

        final reports = snapshot.data ?? [];
        if (reports.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(32),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.history_toggle_off_rounded,
                    size: 40,
                    color: tokens.textMuted,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'No saved reports yet.',
                    style: TextStyle(
                      color: tokens.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Generate a draft and tap Save Report to build a progress timeline.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: tokens.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            ),
          );
        }

        return ListView.separated(
          padding: const EdgeInsets.all(16),
          itemCount: reports.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            final r = reports[index];
            final period = '${_formatDate(r.dateFrom)} – ${_formatDate(r.dateTo)}';
            final modeLabel =
                r.isMinutes ? 'Meeting Minutes' : 'Progress Report';

            return InkWell(
              onTap: () => _openSavedReport(r),
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: tokens.border),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: tokens.projectSoft,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        r.isMinutes
                            ? Icons.fact_check_outlined
                            : Icons.trending_up_rounded,
                        size: 18,
                        color: tokens.projectAccent,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            modeLabel,
                            style: TextStyle(
                              color: tokens.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$period • ${r.messageCount} msgs',
                            style: TextStyle(
                              color: tokens.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!widget.readOnlyAdminView)
                      IconButton(
                        tooltip: 'Delete report',
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 19,
                          color: tokens.textMuted,
                        ),
                        onPressed: () => _deleteSavedReport(r),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _ModeCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final bool selected;
  final PcTokens tokens;
  final VoidCallback onTap;

  const _ModeCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected ? tokens.projectSoft : tokens.surfaceSubtle,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? tokens.projectAccent : tokens.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: 20,
              color: selected ? tokens.projectAccent : tokens.textSecondary,
            ),
            const SizedBox(height: 8),
            Text(
              title,
              style: TextStyle(
                color: tokens.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: TextStyle(
                color: tokens.textSecondary,
                fontSize: 11.5,
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final PcTokens tokens;

  const _StatChip({
    required this.icon,
    required this.label,
    required this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: tokens.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: tokens.textSecondary),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: tokens.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
