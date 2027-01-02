const {
  admin,
  initFirebaseAdmin,
  setCorsHeaders,
  verifyBearerToken,
} = require('./_firebase');

const MAX_MESSAGES = 250;
const LOW_ACTIVITY_THRESHOLD = 8;

function formatTimestamp(ts) {
  if (!ts) return '';
  const d = typeof ts.toDate === 'function' ? ts.toDate() : new Date(ts);
  if (Number.isNaN(d.getTime())) return '';
  return d.toISOString().replace('T', ' ').slice(0, 16);
}

function formatPoll(poll) {
  if (!poll || typeof poll !== 'object') return '';
  const question = String(poll.question || 'Untitled Poll').trim();
  const options = Array.isArray(poll.options) ? poll.options : [];
  const optionParts = options.map((opt) => {
    const label = String(opt.text || opt.label || 'Option').trim();
    const votes = Array.isArray(opt.voterIds)
      ? opt.voterIds.length
      : Number(opt.voteCount || 0);
    return `"${label}" (${votes} votes)`;
  });
  return `[POLL: "${question}" | Options: ${optionParts.join(', ')}]`;
}

function buildTranscript(docs) {
  const lines = [];
  const senders = new Set();
  let pollCount = 0;

  for (const doc of docs) {
    const data = doc.data() || {};
    if (data.deleted === true) continue;

    const sender = String(data.senderName || 'Team Member').trim();
    senders.add(sender);

    const time = formatTimestamp(data.timestamp);
    const parts = [];

    if (data.replyTo && data.replyTo.snippet) {
      const rSender = String(data.replyTo.senderName || 'Colleague').trim();
      const rSnippet = String(data.replyTo.snippet).trim();
      parts.push(`(replying to ${rSender}: "${rSnippet}")`);
    }

    const text = String(data.text || '').trim();
    if (text) {
      parts.push(text);
    }

    if (data.poll) {
      pollCount += 1;
      parts.push(formatPoll(data.poll));
    }

    if (data.media) {
      const kind = String(data.media.kind || 'file').trim();
      parts.push(`[Attached ${kind}]`);
    }

    if (data.noticeId) {
      parts.push(`[Referenced Firm Notice: ${data.noticeId}]`);
    }

    if (parts.length === 0) continue;
    lines.push(`[${time}] ${sender}: ${parts.join(' ')}`);
  }

  return {
    transcript: lines.join('\n'),
    messageCount: lines.length,
    participantCount: senders.size,
    pollCount,
  };
}

function buildPrompt({
  mode,
  projectName,
  dateFromLabel,
  dateToLabel,
  transcript,
  previousReportContext,
}) {
  const sharedRules = `
STRICT GROUNDING RULES:
- Base every statement ONLY on the provided chat transcript${previousReportContext ? ' and the prior report context' : ''}.
- NEVER invent deadlines, decisions, blockers, metrics, or attributions that are not explicitly in the messages${previousReportContext ? ' or prior report' : ''}.
- If a section has no supporting discussion in the transcript, write "Not discussed in this period."
- Be careful not to misattribute an opinion or commitment to the wrong person.
- For key decisions, blockers, and action-item commitments, include brief inline citations with the sender and date from the transcript (e.g., *(Alice, 2027-01-01)*).
- Use clean, professional Markdown formatting (headings, bullet points, bold labels) suitable for editing or sharing with leadership.${
    previousReportContext
      ? '\n- When referencing carried-over blockers or state from the prior report, explicitly note whether they were resolved, updated, or remain ongoing in this period.'
      : ''
  }
`.trim();

  const priorSection = previousReportContext
    ? `\n\nPrior Saved Report (${previousReportContext.periodLabel}) for continuity:\n---\n${previousReportContext.content}\n---`
    : '';

  if (mode === 'minutes') {
    return {
      systemInstruction: `You are an executive secretary drafting structured Meeting & Discussion Minutes from a team project chat.\n${sharedRules}`,
      userPrompt: `Draft Meeting & Discussion Minutes for the project group below.

Project: ${projectName}
Period: ${dateFromLabel} to ${dateToLabel}${priorSection}

Use these exact sections:
# Meeting & Discussion Minutes — ${projectName}
**Period:** ${dateFromLabel} – ${dateToLabel}

## 1. Active Participants
## 2. Topics Discussed
## 3. Decisions & Poll Outcomes
## 4. Action Items & Owners
## 5. Open Questions / Follow-Ups

Transcript (UTC timestamps):
${transcript}`,
    };
  }

  return {
    systemInstruction: `You are a project operations analyst drafting an official Project Progress & Status Report for a supervisor or department head.\n${sharedRules}`,
    userPrompt: `Draft an official Progress & Current-State Report for the project group below.

Project: ${projectName}
Reporting Period: ${dateFromLabel} to ${dateToLabel}${priorSection}

Use these exact sections:
# Project Progress Report — ${projectName}
**Reporting Period:** ${dateFromLabel} – ${dateToLabel}

## 1. Executive Summary
## 2. Current Project State
## 3. Key Progress & Milestones (This Period)
## 4. Decisions & Approvals
## 5. Blockers, Risks & Concerns
## 6. Next Steps

Transcript (UTC timestamps):
${transcript}`,
  };
}

async function callGemini({ apiKey, model, systemInstruction, userPrompt }) {
  const url = `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(
    model,
  )}:generateContent?key=${encodeURIComponent(apiKey)}`;

  const response = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      systemInstruction: {
        parts: [{ text: systemInstruction }],
      },
      contents: [
        {
          role: 'user',
          parts: [{ text: userPrompt }],
        },
      ],
      generationConfig: {
        temperature: 0.2,
        maxOutputTokens: 2048,
      },
    }),
  });

  const payload = await response.json().catch(() => ({}));
  if (!response.ok) {
    const apiMsg =
      (payload && payload.error && payload.error.message) ||
      `Gemini API returned HTTP ${response.status}`;
    const err = new Error(apiMsg);
    err.statusCode = response.status >= 500 ? 502 : response.status;
    throw err;
  }

  const candidate =
    payload &&
    Array.isArray(payload.candidates) &&
    payload.candidates.length > 0
      ? payload.candidates[0]
      : null;
  const parts =
    candidate && candidate.content && Array.isArray(candidate.content.parts)
      ? candidate.content.parts
      : [];
  const text = parts
    .map((p) => (p && typeof p.text === 'string' ? p.text : ''))
    .join('')
    .trim();

  if (!text) {
    const err = new Error('Gemini returned an empty report.');
    err.statusCode = 502;
    throw err;
  }

  return text;
}

/**
 * Vercel Serverless Function: Generate Project Group Report via Gemini
 * POST /api/generate-project-report
 * Requires Authorization: Bearer <Firebase ID Token>
 */
module.exports = async (req, res) => {
  setCorsHeaders(res);

  if (req.method === 'OPTIONS') {
    return res.status(200).end();
  }

  if (req.method !== 'POST') {
    return res
      .status(405)
      .json({ success: false, error: 'Method Not Allowed. Use POST.' });
  }

  try {
    const geminiApiKey = process.env.GEMINI_API_KEY;
    if (!geminiApiKey || !String(geminiApiKey).trim()) {
      return res.status(503).json({
        success: false,
        error:
          'Server configuration incomplete: add GEMINI_API_KEY in Vercel Environment Variables.',
      });
    }

    const app = initFirebaseAdmin();
    const db = admin.firestore(app);
    const caller = await verifyBearerToken(req, app);

    const {
      firmId,
      conversationId,
      mode = 'progress',
      dateFrom,
      dateTo,
      projectName: requestedProjectName,
      includePreviousReport = true,
    } = req.body || {};

    if (!firmId || !conversationId || !dateFrom || !dateTo) {
      return res.status(400).json({
        success: false,
        error:
          'Missing required parameters: firmId, conversationId, dateFrom, dateTo.',
      });
    }

    const normalizedMode = mode === 'minutes' ? 'minutes' : 'progress';
    const fromDate = new Date(dateFrom);
    const toDate = new Date(dateTo);

    if (Number.isNaN(fromDate.getTime()) || Number.isNaN(toDate.getTime())) {
      return res.status(400).json({
        success: false,
        error: 'Invalid dateFrom or dateTo format. Expected ISO-8601 string.',
      });
    }

    if (fromDate > toDate) {
      return res.status(400).json({
        success: false,
        error: 'dateFrom must be earlier than or equal to dateTo.',
      });
    }

    const convRef = db
      .collection('Firms')
      .doc(String(firmId))
      .collection('conversations')
      .doc(String(conversationId));
    const convDoc = await convRef.get();

    if (!convDoc.exists) {
      return res.status(404).json({
        success: false,
        error: 'Project conversation not found.',
      });
    }

    const convData = convDoc.data() || {};
    if (convData.type !== 'project') {
      return res.status(400).json({
        success: false,
        error: 'Reports can only be generated for project groups.',
      });
    }

    if (convData.ownerUid !== caller.uid) {
      return res.status(403).json({
        success: false,
        error: 'Forbidden: only the project group lead can generate reports.',
      });
    }

    const projectName =
      String(convData.name || requestedProjectName || 'Project Group').trim();

    const messagesSnap = await convRef
      .collection('messages')
      .where('timestamp', '>=', admin.firestore.Timestamp.fromDate(fromDate))
      .where('timestamp', '<=', admin.firestore.Timestamp.fromDate(toDate))
      .orderBy('timestamp', 'asc')
      .limit(MAX_MESSAGES + 1)
      .get();

    const truncated = messagesSnap.docs.length > MAX_MESSAGES;
    const docsToProcess = truncated
      ? messagesSnap.docs.slice(0, MAX_MESSAGES)
      : messagesSnap.docs;

    const { transcript, messageCount, participantCount, pollCount } =
      buildTranscript(docsToProcess);

    const dateFromLabel = fromDate.toISOString().slice(0, 10);
    const dateToLabel = toDate.toISOString().slice(0, 10);

    let previousReportContext = null;
    if (includePreviousReport !== false) {
      const prevSnap = await db
        .collection('Firms')
        .doc(String(firmId))
        .collection('projects')
        .doc(String(conversationId))
        .collection('reports')
        .orderBy('createdAt', 'desc')
        .limit(1)
        .get();

      if (!prevSnap.empty) {
        const prev = prevSnap.docs[0].data() || {};
        const prevContent = String(prev.content || '').trim();
        if (prevContent) {
          const prevFrom = formatTimestamp(prev.dateFrom).slice(0, 10) || 'prior';
          const prevTo = formatTimestamp(prev.dateTo).slice(0, 10) || 'period';
          previousReportContext = {
            periodLabel: `${prevFrom} to ${prevTo}`,
            content:
              prevContent.length > 3500
                ? `${prevContent.slice(0, 3500)}\n...[truncated]`
                : prevContent,
          };
        }
      }
    }

    if (messageCount === 0) {
      return res.status(200).json({
        success: true,
        report: `# ${
          normalizedMode === 'minutes'
            ? 'Meeting & Discussion Minutes'
            : 'Project Progress Report'
        } — ${projectName}\n**Period:** ${dateFromLabel} – ${dateToLabel}\n\nNo messages were posted in this project group during the selected date range.`,
        mode: normalizedMode,
        projectName,
        dateFrom: fromDate.toISOString(),
        dateTo: toDate.toISOString(),
        messageCount: 0,
        participantCount: 0,
        pollCount: 0,
        lowActivity: true,
        truncated: false,
        usedPreviousReport: false,
      });
    }

    const model = process.env.GEMINI_MODEL || 'gemini-2.5-flash';
    const { systemInstruction, userPrompt } = buildPrompt({
      mode: normalizedMode,
      projectName,
      dateFromLabel,
      dateToLabel,
      transcript,
      previousReportContext,
    });

    const report = await callGemini({
      apiKey: geminiApiKey.trim(),
      model,
      systemInstruction,
      userPrompt,
    });

    return res.status(200).json({
      success: true,
      report,
      mode: normalizedMode,
      projectName,
      dateFrom: fromDate.toISOString(),
      dateTo: toDate.toISOString(),
      messageCount,
      participantCount,
      pollCount,
      lowActivity: messageCount < LOW_ACTIVITY_THRESHOLD,
      truncated,
      usedPreviousReport: Boolean(previousReportContext),
    });
  } catch (error) {
    const statusCode = error.statusCode || 500;
    console.error('[api/generate-project-report] Error:', error);
    return res.status(statusCode).json({
      success: false,
      error: error.message || 'Internal server error.',
    });
  }
};
