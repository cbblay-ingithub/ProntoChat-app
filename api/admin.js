const {
  admin,
  initFirebaseAdmin,
  setCorsHeaders,
  verifyBearerToken,
  assertCallerIsFirmAdmin,
} = require('./_firebase');

/**
 * Vercel Serverless Function: Administrative Operations
 * POST /api/admin
 * Requires Authorization: Bearer <Firebase ID Token>
 * Actions: "verifyFirm", "updateMemberStatus"
 */
module.exports = async (req, res) => {
  setCorsHeaders(res);

  if (req.method === 'OPTIONS') {
    return res.status(200).end();
  }

  if (req.method !== 'POST') {
    return res.status(405).json({ success: false, error: 'Method Not Allowed. Use POST.' });
  }

  try {
    const app = initFirebaseAdmin();
    const db = admin.firestore(app);

    const { action, firmId, targetUid, status } = req.body || {};

    if (!action || !firmId) {
      return res.status(400).json({
        success: false,
        error: 'Missing required parameters: action and firmId.',
      });
    }

    if (action === 'verifyFirm') {
      const firmDoc = await db.collection('Firms').doc(firmId).get();
      if (!firmDoc.exists) {
        return res.status(200).json({ success: true, exists: false });
      }
      const data = firmDoc.data() || {};
      if (data.status === 'suspended') {
        return res.status(200).json({
          success: true,
          exists: false,
          suspended: true,
        });
      }
      const rawColor = String(data.primaryColor || data.accentHex || '').trim();
      const primaryColor = /^#[0-9A-Fa-f]{6}$/.test(rawColor)
        ? rawColor.toUpperCase()
        : '#3B82F6';
      return res.status(200).json({
        success: true,
        exists: true,
        firmId: firmDoc.id,
        name: data.name || 'Corporate Workspace',
        primaryColor,
      });
    }

    // All state-mutating admin actions require verified Firebase ID token + firm admin check
    const caller = await verifyBearerToken(req, app);
    await assertCallerIsFirmAdmin(db, firmId, caller.uid);

    if (action === 'updateMemberStatus' && targetUid && status) {
      const allowedStatuses = new Set(['active', 'approved', 'revoked', 'pending']);
      if (!allowedStatuses.has(status)) {
        return res.status(400).json({
          success: false,
          error: `Invalid status '${status}'.`,
        });
      }

      const batch = db.batch();
      batch.set(
        db.collection('Memberships').doc(targetUid),
        {
          status,
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
      batch.set(
        db.collection('Firms').doc(firmId).collection('members').doc(targetUid),
        {
          status: status === 'approved' ? 'active' : status,
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
      await batch.commit();

      return res.status(200).json({
        success: true,
        targetUid,
        status,
        message: `Membership status updated to ${status}.`,
      });
    }

    return res.status(400).json({
      success: false,
      error: `Unknown action '${action}'.`,
    });
  } catch (error) {
    const code = error.statusCode || 500;
    console.error('Serverless admin error:', error);
    return res.status(code).json({
      success: false,
      error: error.message || 'Internal Server Error',
    });
  }
};
