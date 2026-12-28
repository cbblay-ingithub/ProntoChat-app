const admin = require('firebase-admin');

function initFirebaseAdmin() {
  if (admin.apps.length > 0) {
    return admin.app();
  }

  if (process.env.FIREBASE_SERVICE_ACCOUNT) {
    const serviceAccount = typeof process.env.FIREBASE_SERVICE_ACCOUNT === 'string'
      ? JSON.parse(process.env.FIREBASE_SERVICE_ACCOUNT)
      : process.env.FIREBASE_SERVICE_ACCOUNT;
    return admin.initializeApp({
      credential: admin.credential.cert(serviceAccount),
    });
  }

  const projectId = process.env.FIREBASE_PROJECT_ID || 'prontochat-3b974';
  const clientEmail = process.env.FIREBASE_CLIENT_EMAIL;
  const privateKey = process.env.FIREBASE_PRIVATE_KEY
    ? process.env.FIREBASE_PRIVATE_KEY.replace(/\\n/g, '\n')
    : undefined;

  if (clientEmail && privateKey) {
    return admin.initializeApp({
      credential: admin.credential.cert({
        projectId,
        clientEmail,
        privateKey,
      }),
    });
  }

  return admin.initializeApp({ projectId });
}

function setCorsHeaders(res) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  res.setHeader(
    'Access-Control-Allow-Headers',
    'X-Requested-With, Content-Type, Authorization, Accept, Origin',
  );
  res.setHeader('Access-Control-Max-Age', '86400');
}

async function verifyBearerToken(req, app) {
  const authHeader = req.headers && (req.headers.authorization || req.headers.Authorization);
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    const err = new Error('Missing or invalid Authorization Bearer token.');
    err.statusCode = 401;
    throw err;
  }

  const idToken = authHeader.slice('Bearer '.length).trim();
  if (!idToken) {
    const err = new Error('Empty Authorization Bearer token.');
    err.statusCode = 401;
    throw err;
  }

  try {
    return await admin.auth(app).verifyIdToken(idToken);
  } catch (e) {
    const err = new Error('Invalid or expired authentication token.');
    err.statusCode = 401;
    throw err;
  }
}

async function assertCallerIsFirmAdmin(db, firmId, callerUid) {
  const firmDoc = await db.collection('Firms').doc(firmId).get();
  if (!firmDoc.exists) {
    const err = new Error(`Firm '${firmId}' not found.`);
    err.statusCode = 404;
    throw err;
  }

  const firmData = firmDoc.data() || {};
  if (firmData.ownerUid === callerUid || firmData.adminId === callerUid) {
    return firmDoc;
  }

  const memberDoc = await db
    .collection('Firms')
    .doc(firmId)
    .collection('members')
    .doc(callerUid)
    .get();
  const role = (memberDoc.exists && memberDoc.data() && memberDoc.data().role) || '';
  if (memberDoc.exists && memberDoc.data().status === 'active' && (role === 'admin' || role === 'super_admin')) {
    return firmDoc;
  }

  const err = new Error('Forbidden: firm administrator privileges required.');
  err.statusCode = 403;
  throw err;
}

module.exports = {
  admin,
  initFirebaseAdmin,
  setCorsHeaders,
  verifyBearerToken,
  assertCallerIsFirmAdmin,
};
