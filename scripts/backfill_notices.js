#!/usr/bin/env node
/**
 * Idempotently backfills legacy notice documents in `Firms/{firmId}/notices`
 * (and `Firms/{firmId}/noticeIndex`) so every notice has:
 *   - `pinned` (boolean, defaults to `false`)
 *   - `status` (string, defaults to `'published'`)
 *   - `createdAt` (Timestamp, defaults to `updatedAt` or serverTimestamp)
 *   - `audienceKeys` containing `'all'` alongside `'firm'` for firm-wide notices
 *
 * Usage:
 *   node scripts/backfill_notices.js [--firm <firmId>] [--dry-run]
 */

const { admin, initFirebaseAdmin } = require('../api/_firebase');

function parseArgs(argv) {
  const args = { firmId: null, dryRun: false };
  for (let i = 2; i < argv.length; i++) {
    const token = argv[i];
    if (token === '--dry-run') {
      args.dryRun = true;
    } else if (token === '--firm' && i + 1 < argv.length) {
      args.firmId = argv[++i];
    } else if (token.startsWith('--firm=')) {
      args.firmId = token.slice('--firm='.length);
    }
  }
  return args;
}

function buildAudienceKeysPatch(data) {
  const rawKeys = Array.isArray(data.audienceKeys)
    ? data.audienceKeys.map((k) => String(k))
    : [];
  const nextKeys = [...rawKeys];
  let changed = false;

  if (nextKeys.includes('firm') && !nextKeys.includes('all')) {
    nextKeys.push('all');
    changed = true;
  }

  if (nextKeys.length === 0) {
    const audienceType = data.audienceType || 'firm';
    if (audienceType === 'firm') {
      nextKeys.push('all', 'firm');
      changed = true;
    } else if (audienceType === 'department') {
      const targetIds = Array.isArray(data.targetDepartmentIds)
        ? data.targetDepartmentIds
        : [];
      for (const id of targetIds) {
        const key = `dept:${id}`;
        if (id && !nextKeys.includes(key)) nextKeys.push(key);
      }
      if (data.authorId) {
        const authorKey = `user:${data.authorId}`;
        if (!nextKeys.includes(authorKey)) nextKeys.push(authorKey);
      }
      changed = nextKeys.length > 0;
    } else if (audienceType === 'users') {
      const targetUsers = Array.isArray(data.targetUserIds)
        ? data.targetUserIds
        : [];
      for (const uid of targetUsers) {
        const key = `user:${uid}`;
        if (uid && !nextKeys.includes(key)) nextKeys.push(key);
      }
      if (data.authorId) {
        const authorKey = `user:${data.authorId}`;
        if (!nextKeys.includes(authorKey)) nextKeys.push(authorKey);
      }
      changed = nextKeys.length > 0;
    }
  }

  return changed ? nextKeys : null;
}

function computePatch(data) {
  const patch = {};
  if (typeof data.pinned !== 'boolean') {
    patch.pinned = false;
  }
  if (typeof data.status !== 'string' || data.status.trim() === '') {
    patch.status = 'published';
  }
  if (!data.createdAt) {
    patch.createdAt =
      data.updatedAt || admin.firestore.FieldValue.serverTimestamp();
  }
  const patchedKeys = buildAudienceKeysPatch(data);
  if (patchedKeys) {
    patch.audienceKeys = patchedKeys;
  }
  return patch;
}

async function backfillFirmNotices(db, firmId, { dryRun }) {
  const noticesSnap = await db
    .collection('Firms')
    .doc(firmId)
    .collection('notices')
    .get();

  let scanned = 0;
  let updated = 0;
  let batch = db.batch();
  let batchOps = 0;

  async function flushBatch() {
    if (batchOps > 0 && !dryRun) {
      await batch.commit();
    }
    batch = db.batch();
    batchOps = 0;
  }

  for (const doc of noticesSnap.docs) {
    scanned++;
    const patch = computePatch(doc.data() || {});
    const keys = Object.keys(patch);
    if (keys.length === 0) continue;

    updated++;
    if (dryRun) {
      console.log(
        `[dry-run] Firms/${firmId}/notices/${doc.id} <- ${JSON.stringify(keys)}`,
      );
      continue;
    }

    batch.update(doc.ref, patch);
    batchOps++;

    const indexRef = db
      .collection('Firms')
      .doc(firmId)
      .collection('noticeIndex')
      .doc(doc.id);
    const indexPatch = {};
    if ('pinned' in patch) indexPatch.pinned = patch.pinned;
    if ('status' in patch) indexPatch.status = patch.status;
    if ('createdAt' in patch) indexPatch.createdAt = patch.createdAt;
    if (Object.keys(indexPatch).length > 0) {
      batch.set(indexRef, indexPatch, { merge: true });
      batchOps++;
    }

    if (batchOps >= 400) {
      await flushBatch();
    }
  }

  await flushBatch();
  return { scanned, updated };
}

async function main() {
  const { firmId, dryRun } = parseArgs(process.argv);
  initFirebaseAdmin();
  const db = admin.firestore();

  const firmIds = [];
  if (firmId) {
    firmIds.push(firmId);
  } else {
    const firmsSnap = await db.collection('Firms').select().get();
    for (const doc of firmsSnap.docs) {
      firmIds.push(doc.id);
    }
  }

  let totalScanned = 0;
  let totalUpdated = 0;

  for (const id of firmIds) {
    const { scanned, updated } = await backfillFirmNotices(db, id, { dryRun });
    totalScanned += scanned;
    totalUpdated += updated;
    if (scanned > 0) {
      console.log(
        `Firm ${id}: scanned=${scanned}, ${dryRun ? 'wouldUpdate' : 'updated'}=${updated}`,
      );
    }
  }

  console.log(
    `Done (${dryRun ? 'dry-run' : 'live'}). firms=${firmIds.length}, scanned=${totalScanned}, updated=${totalUpdated}`,
  );
}

main().catch((err) => {
  console.error('[backfill_notices] Failed:', err);
  process.exit(1);
});
