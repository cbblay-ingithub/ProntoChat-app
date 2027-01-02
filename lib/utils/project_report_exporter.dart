import 'dart:convert';
import 'dart:typed_data';
import 'package:share_plus/share_plus.dart';

/// Utilities for exporting Project Group reports as firm-branded HTML
/// (print-to-PDF ready) or Markdown files via `share_plus`.
class ProjectReportExporter {
  const ProjectReportExporter._();

  static String _escapeHtml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }

  static String _formatInlineMarkdown(String line) {
    var escaped = _escapeHtml(line);
    escaped = escaped.replaceAllMapped(
      RegExp(r'\*\*(.+?)\*\*'),
      (m) => '<strong>${m.group(1)}</strong>',
    );
    escaped = escaped.replaceAllMapped(
      RegExp(r'`(.+?)`'),
      (m) => '<code>${m.group(1)}</code>',
    );
    return escaped;
  }

  static String _markdownToHtmlBody(String markdown) {
    final lines = markdown.split('\n');
    final buf = StringBuffer();
    var inList = false;

    void closeList() {
      if (inList) {
        buf.writeln('</ul>');
        inList = false;
      }
    }

    for (final rawLine in lines) {
      final line = rawLine.trimRight();
      final trimmed = line.trim();

      if (trimmed.isEmpty) {
        closeList();
        continue;
      }

      if (trimmed.startsWith('### ')) {
        closeList();
        buf.writeln('<h3>${_formatInlineMarkdown(trimmed.substring(4))}</h3>');
      } else if (trimmed.startsWith('## ')) {
        closeList();
        buf.writeln('<h2>${_formatInlineMarkdown(trimmed.substring(3))}</h2>');
      } else if (trimmed.startsWith('# ')) {
        closeList();
        buf.writeln('<h1>${_formatInlineMarkdown(trimmed.substring(2))}</h1>');
      } else if (trimmed.startsWith('- ') || trimmed.startsWith('* ')) {
        if (!inList) {
          buf.writeln('<ul>');
          inList = true;
        }
        buf.writeln('<li>${_formatInlineMarkdown(trimmed.substring(2))}</li>');
      } else if (trimmed == '---') {
        closeList();
        buf.writeln('<hr />');
      } else {
        closeList();
        buf.writeln('<p>${_formatInlineMarkdown(trimmed)}</p>');
      }
    }

    closeList();
    return buf.toString();
  }

  /// Builds a clean, print-ready HTML document styled with the firm's brand color.
  static String buildBrandedHtml({
    required String firmName,
    required String primaryColorHex,
    required String projectName,
    required String modeLabel,
    required String periodLabel,
    required String markdownContent,
  }) {
    final safeColor = RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(primaryColorHex)
        ? primaryColorHex
        : '#3B82F6';
    final bodyHtml = _markdownToHtmlBody(markdownContent);
    final generatedAt = DateTime.now().toUtc().toIso8601String().slice(0, 16);

    return '''<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>${_escapeHtml(projectName)} — ${_escapeHtml(modeLabel)}</title>
  <style>
    :root { --brand: $safeColor; }
    * { box-sizing: border-box; }
    body {
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      color: #111827;
      background: #f8fafc;
      margin: 0;
      padding: 32px 16px;
      line-height: 1.6;
    }
    .sheet {
      max-width: 820px;
      margin: 0 auto;
      background: #ffffff;
      border: 1px solid #e2e8f0;
      border-radius: 12px;
      overflow: hidden;
    }
    .banner {
      background: var(--brand);
      color: #ffffff;
      padding: 24px 32px;
    }
    .firm {
      font-size: 12px;
      font-weight: 700;
      letter-spacing: 0.08em;
      text-transform: uppercase;
      opacity: 0.9;
    }
    .doc-title {
      font-size: 22px;
      font-weight: 700;
      margin: 6px 0 4px;
    }
    .meta {
      font-size: 13px;
      opacity: 0.92;
    }
    .content {
      padding: 28px 32px;
    }
    h1 { font-size: 20px; margin: 0 0 12px; color: #0f172a; }
    h2 {
      font-size: 15px;
      margin: 22px 0 8px;
      padding-bottom: 4px;
      border-bottom: 1px solid #e2e8f0;
      color: var(--brand);
    }
    h3 { font-size: 14px; margin: 14px 0 6px; color: #1e293b; }
    p { margin: 8px 0; font-size: 14px; }
    ul { margin: 6px 0 12px; padding-left: 20px; }
    li { margin: 4px 0; font-size: 14px; }
    code {
      background: #f1f5f9;
      padding: 1px 5px;
      border-radius: 4px;
      font-size: 12.5px;
    }
    .footer {
      padding: 14px 32px;
      background: #f8fafc;
      border-top: 1px solid #e2e8f0;
      font-size: 11.5px;
      color: #64748b;
    }
    @media print {
      body { background: #ffffff; padding: 0; }
      .sheet { border: none; border-radius: 0; }
    }
  </style>
</head>
<body>
  <div class="sheet">
    <div class="banner">
      <div class="firm">${_escapeHtml(firmName)}</div>
      <div class="doc-title">${_escapeHtml(projectName)} — ${_escapeHtml(modeLabel)}</div>
      <div class="meta">Period: ${_escapeHtml(periodLabel)}</div>
    </div>
    <div class="content">
      $bodyHtml
    </div>
    <div class="footer">
      Generated via ProntoChat • $generatedAt UTC
    </div>
  </div>
</body>
</html>''';
  }

  /// Shares a firm-branded HTML file (openable in browser / printable to PDF).
  static Future<void> shareBrandedHtml({
    required String firmName,
    required String primaryColorHex,
    required String projectName,
    required String modeLabel,
    required String periodLabel,
    required String markdownContent,
  }) async {
    final html = buildBrandedHtml(
      firmName: firmName,
      primaryColorHex: primaryColorHex,
      projectName: projectName,
      modeLabel: modeLabel,
      periodLabel: periodLabel,
      markdownContent: markdownContent,
    );
    final slug = projectName
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    final fileName = '${slug.isEmpty ? 'project' : slug}-report.html';

    await Share.shareXFiles(
      [
        XFile.fromData(
          Uint8List.fromList(utf8.encode(html)),
          mimeType: 'text/html',
          name: fileName,
        ),
      ],
      subject: '$projectName — $modeLabel ($periodLabel)',
    );
  }
}

extension _StringSlice on String {
  String slice(int start, int end) =>
      length >= end ? substring(start, end) : this;
}
