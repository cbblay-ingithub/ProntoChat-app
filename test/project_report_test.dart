import 'package:flutter_test/flutter_test.dart';
import 'package:pronto_chat/models/project_report.dart';
import 'package:pronto_chat/utils/project_report_exporter.dart';

void main() {
  group('ProjectReportExporter', () {
    test('builds branded HTML with headings, lists, inline formatting, and escapes XSS', () {
      final html = ProjectReportExporter.buildBrandedHtml(
        firmName: 'Acme & Co <Corp>',
        primaryColorHex: '#1E40AF',
        projectName: 'Q1 Launch',
        modeLabel: 'Progress Report',
        periodLabel: '2027-01-01 – 2027-01-07',
        markdownContent: '''
# Executive Summary
**Status:** On track for `v1.0`

## Blockers
- Waiting on <script>alert(1)</script> sign-off
* Vendor quote pending
''',
      );

      expect(html, contains('--brand: #1E40AF;'));
      expect(html, contains('Acme &amp; Co &lt;Corp&gt;'));
      expect(html, contains('<h1>Executive Summary</h1>'));
      expect(html, contains('<h2>Blockers</h2>'));
      expect(html, contains('<strong>Status:</strong> On track for <code>v1.0</code>'));
      expect(html, contains('<ul>'));
      expect(html, contains('&lt;script&gt;alert(1)&lt;/script&gt;'));
      expect(html, isNot(contains('<script>')));
    });

    test('falls back to default brand color when hex is invalid', () {
      final html = ProjectReportExporter.buildBrandedHtml(
        firmName: 'Acme',
        primaryColorHex: 'not-a-color',
        projectName: 'Alpha',
        modeLabel: 'Meeting Minutes',
        periodLabel: '2027-01-01 – 2027-01-01',
        markdownContent: 'Hello world',
      );

      expect(html, contains('--brand: #3B82F6;'));
    });
  });

  group('ProjectReport', () {
    test('isMinutes reflects mode', () {
      final now = DateTime(2027, 1, 2);
      final minutes = ProjectReport(
        reportId: 'r1',
        firmId: 'f1',
        projectId: 'p1',
        mode: 'minutes',
        content: '# Minutes',
        dateFrom: now,
        dateTo: now,
        messageCount: 10,
        participantCount: 3,
        pollCount: 1,
        createdBy: 'u1',
        createdAt: now,
        updatedAt: now,
      );
      final progress = ProjectReport(
        reportId: 'r2',
        firmId: 'f1',
        projectId: 'p1',
        mode: 'progress',
        content: '# Progress',
        dateFrom: now,
        dateTo: now,
        messageCount: 10,
        participantCount: 3,
        pollCount: 1,
        createdBy: 'u1',
        createdAt: now,
        updatedAt: now,
      );

      expect(minutes.isMinutes, isTrue);
      expect(progress.isMinutes, isFalse);
    });
  });
}
