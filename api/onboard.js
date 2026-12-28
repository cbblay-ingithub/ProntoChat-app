const {
  admin,
  initFirebaseAdmin,
  setCorsHeaders,
  verifyBearerToken,
} = require('./_firebase');

async function findPreApprovedStaffDoc(db, firmId, cleanEmail) {
  const col = db.collection('Firms').doc(firmId).collection('PreApprovedStaff');
  const directDoc = await col.doc(cleanEmail).get();
  if (directDoc.exists) {
    return directDoc;
  }

  const querySnap = await col.where('email', '==', cleanEmail).limit(1).get();
  if (!querySnap.empty) {
    return querySnap.docs[0];
  }
  return null;
}

/**
 * Vercel Serverless Function: Onboarding & Pre-approval Verification
 * POST /api/onboard
 * Body: { firmId, email, uid (optional), action: "check" | "claim" }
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

    const { firmId, email, uid, action = 'check' } = req.body || {};

    if (!firmId || !email) {
      return res.status(400).json({
        success: false,
        error: 'Missing required parameters: firmId and email are required.',
      });
    }

    const cleanEmail = String(email).trim().toLowerCase();
    const staffDoc = await findPreApprovedStaffDoc(db, firmId, cleanEmail);

    if (!staffDoc) {
      return res.status(200).json({
        success: true,
        isPreApproved: false,
        message: 'Email is not pre-approved for this firm.',
      });
    }

    const staffData = staffDoc.data() || {};

    if (action === 'claim') {
      const caller = await verifyBearerToken(req, app);
      const targetUid = uid || caller.uid;
      if (caller.uid !== targetUid) {
        return res.status(403).json({
          success: false,
          error: 'Forbidden: token UID does not match claimed UID.',
        });
      }
      if (!caller.email || caller.email.trim().toLowerCase() !== cleanEmail) {
        return res.status(403).json({
          success: false,
          error: 'Forbidden: authenticated email does not match invitation email.',
        });
      }

      const assignedRole = ['admin', 'lead', 'employee'].includes(staffData.role)
        ? staffData.role
        : 'employee';

      const batch = db.batch();
      batch.update(staffDoc.ref, {
        status: 'joined',
        claimedByUid: caller.uid,
        claimedAt: admin.firestore.FieldValue.serverTimestamp(),
      });

      batch.set(
        db.collection('Memberships').doc(caller.uid),
        {
          uid: caller.uid,
          firmId,
          email: cleanEmail,
          role: assignedRole,
          status: 'active',
          ...(staffData.departmentId ? { departmentId: staffData.departmentId } : {}),
          jobTitle: staffData.jobTitle || 'Employee',
          createdAt: admin.firestore.FieldValue.serverTimestamp(),
          joinedAt: admin.firestore.FieldValue.serverTimestamp(),
          approvedAt: admin.firestore.FieldValue.serverTimestamp(),
        },
        { merge: true },
      );

      batch.set(
        db.collection('Firms').doc(firmId).collection('members').doc(caller.uid),
        {
          uid: caller.uid,
          name: staffData.name || caller.name || cleanEmail.split('@')[0],
          email: cleanEmail,
          role: assignedRole,
          status: 'active',
          ...(staffData.departmentId ? { departmentId: staffData.departmentId } : {}),
          avatarUrl: '',
          createdAt: admin.firestore.FieldValue.serverTimestamp(),
          joinedAt: admin.firestore.FieldValue.serverTimestamp(),
        },
        { merge: true },
      );

      await batch.commit();

      return res.status(200).json({
        success: true,
        isPreApproved: true,
        claimed: true,
        membershipStatus: 'active',
      });
    }

    return res.status(200).json({
      success: true,
      isPreApproved: true,
      status: staffData.status || 'invited',
      name: staffData.name,
      jobTitle: staffData.jobTitle,
    });
  } catch (error) {
    const code = error.statusCode || 500;
    console.error('Serverless onboarding error:', error);
    return res.status(code).json({
      success: false,
      error: error.message || 'Internal Server Error',
    });
  }
};
