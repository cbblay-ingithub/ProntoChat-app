const crypto = require('crypto');
const {
  admin,
  initFirebaseAdmin,
  setCorsHeaders,
  verifyBearerToken,
} = require('./_firebase');

const OTP_TTL_MS = 10 * 60 * 1000; // 10 minutes
const OTP_RESEND_COOLDOWN_MS = 60 * 1000; // 60 seconds
const OTP_HOURLY_WINDOW_MS = 60 * 60 * 1000; // 1 hour
const OTP_MAX_SENDS_PER_HOUR = 5;
const OTP_MAX_ATTEMPTS = 5;
const VERIFICATION_TOKEN_TTL_MS = 15 * 60 * 1000; // 15 minutes

const ALLOWED_THEMES = new Set(['calm', 'harmony', 'contrast', 'balanced', 'playful']);

const DISPOSABLE_DOMAINS = new Set([
  '10minutemail.com',
  'fakeinbox.com',
  'getnada.com',
  'guerrillamail.com',
  'maildrop.cc',
  'mailinator.com',
  'sharklasers.com',
  'temp-mail.org',
  'tempmail.com',
  'throwawaymail.com',
  'trashmail.com',
  'yopmail.com',
]);

const EMAIL_REGEX = /^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)+$/;
const HEX_COLOR_REGEX = /^#[0-9A-Fa-f]{6}$/;

function getHmacSecret() {
  const secret =
    process.env.OTP_HMAC_SECRET ||
    process.env.FIREBASE_PRIVATE_KEY ||
    process.env.FIREBASE_SERVICE_ACCOUNT;
  if (!secret) {
    const err = new Error(
      'Server configuration incomplete: set OTP_HMAC_SECRET in Vercel environment variables.',
    );
    err.statusCode = 500;
    throw err;
  }
  return String(secret);
}

function sha256Hex(input) {
  return crypto.createHash('sha256').update(String(input)).digest('hex');
}

function hmacHex(secret, payload) {
  return crypto.createHmac('sha256', secret).update(String(payload)).digest('hex');
}

function escapeHtml(value) {
  return String(value || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function validateCorporateEmail(rawEmail) {
  const clean = String(rawEmail || '').trim().toLowerCase();
  if (!clean || clean.length > 254 || !EMAIL_REGEX.test(clean)) {
    return { valid: false, error: 'Please enter a valid email address.' };
  }
  const domain = clean.split('@')[1] || '';
  if (DISPOSABLE_DOMAINS.has(domain)) {
    return {
      valid: false,
      error: 'Disposable email addresses are not permitted for firm registration.',
    };
  }
  return { valid: true, email: clean, domain };
}

function sanitizeBrandHex(rawColor) {
  const trimmed = String(rawColor || '').trim().toUpperCase();
  return HEX_COLOR_REGEX.test(trimmed) ? trimmed : '#2563EB';
}

function createVerificationToken(secret, email, nowMs = Date.now()) {
  const payloadObj = {
    email: String(email).trim().toLowerCase(),
    exp: nowMs + VERIFICATION_TOKEN_TTL_MS,
    purpose: 'register_firm',
  };
  const encodedPayload = Buffer.from(JSON.stringify(payloadObj), 'utf8').toString('base64url');
  const sig = crypto.createHmac('sha256', secret).update(encodedPayload).digest('base64url');
  return `${encodedPayload}.${sig}`;
}

function verifyVerificationToken(secret, token, expectedEmail, nowMs = Date.now()) {
  if (!token || typeof token !== 'string' || !token.includes('.')) {
    return { valid: false, error: 'Invalid verification session. Please verify your email again.' };
  }
  const [encodedPayload, providedSig] = token.split('.');
  if (!encodedPayload || !providedSig) {
    return { valid: false, error: 'Malformed verification token.' };
  }

  const expectedSig = crypto
    .createHmac('sha256', secret)
    .update(encodedPayload)
    .digest('base64url');

  const bufA = Buffer.from(providedSig);
  const bufB = Buffer.from(expectedSig);
  if (bufA.length !== bufB.length || !crypto.timingSafeEqual(bufA, bufB)) {
    return { valid: false, error: 'Verification signature mismatch.' };
  }

  let payload;
  try {
    payload = JSON.parse(Buffer.from(encodedPayload, 'base64url').toString('utf8'));
  } catch (_) {
    return { valid: false, error: 'Corrupted verification token.' };
  }

  if (payload.purpose !== 'register_firm' || payload.email !== expectedEmail) {
    return { valid: false, error: 'Verification token does not match the submitted email.' };
  }

  if (typeof payload.exp !== 'number' || nowMs > payload.exp) {
    return {
      valid: false,
      error: 'Verification session expired. Please request a fresh verification code.',
    };
  }

  return { valid: true, payload };
}

function resolveBannerUrl({ req, primaryColor }) {
  const safeHex = sanitizeBrandHex(primaryColor).slice(1);
  const cloudName = process.env.CLOUDINARY_CLOUD_NAME || 'dj4miyael';
  const cloudBannerKey = process.env.CLOUDINARY_OTP_BANNER_KEY;

  if (cloudBannerKey && String(cloudBannerKey).trim().length > 0) {
    const cleanKey = String(cloudBannerKey).trim().replace(/^\/+/, '');
    return `https://res.cloudinary.com/${cloudName}/image/upload/w_1072,c_scale,bo_8px_solid_rgb:${safeHex},r_24,f_png,q_auto/${cleanKey}`;
  }

  const configuredOrigin = process.env.PUBLIC_APP_ORIGIN;
  if (configuredOrigin && configuredOrigin.startsWith('http')) {
    return `${configuredOrigin.replace(/\/+$/, '')}/assets/otp_banner_2d.png`;
  }

  const host = req && req.headers && (req.headers['x-forwarded-host'] || req.headers.host);
  if (host && !String(host).includes('localhost') && !String(host).startsWith('127.0.0.1')) {
    return `https://${host}/assets/otp_banner_2d.png`;
  }

  return 'https://bridge-sigma-plum.vercel.app/assets/otp_banner_2d.png';
}

function buildVerificationEmail({ otp, adminName, firmName, primaryColor, bannerUrl }) {
  const brandHex = sanitizeBrandHex(primaryColor);
  const safeAdmin = escapeHtml(adminName || 'Administrator');
  const safeFirm = escapeHtml(firmName || 'Your Workspace');
  const safeOtp = escapeHtml(otp);
  const safeBanner = escapeHtml(bannerUrl);

  const subject = `${otp} is your ProntoChat verification code`;

  const text = [
    `ProntoChat Workspace Verification`,
    ``,
    `Hi ${adminName || 'Administrator'},`,
    ``,
    `Use the 6-digit verification code below to confirm your email and finish setting up ${firmName || 'your workspace'} on ProntoChat:`,
    ``,
    `    ${otp}`,
    ``,
    `This code expires in 10 minutes and can only be used once.`,
    ``,
    `If you did not initiate this request, you can safely ignore this email — no workspace will be created without this code.`,
  ].join('\n');

  const html = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <meta name="color-scheme" content="light dark" />
  <meta name="supported-color-schemes" content="light dark" />
  <title>Verify your ProntoChat workspace</title>
</head>
<body style="margin:0;padding:0;background-color:#F1F5F9;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;-webkit-font-smoothing:antialiased;">
  <div style="display:none;max-height:0;overflow:hidden;opacity:0;color:transparent;">
    Your ProntoChat verification code for ${safeFirm} is ${safeOtp} — valid for 10 minutes.
  </div>
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="background-color:#F1F5F9;padding:32px 12px;">
    <tr>
      <td align="center">
        <table role="presentation" width="580" cellpadding="0" cellspacing="0" border="0" style="max-width:580px;width:100%;background-color:#FFFFFF;border-radius:18px;border:1px solid #E2E8F0;overflow:hidden;">
          <!-- Top Dynamic Brand Accent Strip -->
          <tr>
            <td style="height:6px;background-color:${brandHex};font-size:0;line-height:0;">&nbsp;</td>
          </tr>

          <!-- Brand Header -->
          <tr>
            <td style="padding:24px 32px 12px 32px;">
              <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">
                <tr>
                  <td align="left" style="font-size:18px;font-weight:800;color:#0F172A;letter-spacing:-0.3px;">
                    ProntoChat
                  </td>
                  <td align="right">
                    <span style="display:inline-block;padding:4px 10px;border-radius:999px;background-color:#F8FAFC;border:1px solid #CBD5E1;font-size:11px;font-weight:700;color:#475569;letter-spacing:0.4px;">
                      WORKSPACE SETUP
                    </span>
                  </td>
                </tr>
              </table>
            </td>
          </tr>

          <!-- Bespoke 2D Editorial Illustration -->
          <tr>
            <td align="center" style="padding:8px 32px 16px 32px;">
              <div style="background-color:#F4F7FB;border-radius:14px;border:1px solid #E2E8F0;overflow:hidden;">
                <img
                  src="${safeBanner}"
                  alt="ProntoChat secure workspace email verification illustration"
                  width="514"
                  style="display:block;width:100%;max-width:514px;height:auto;border:0;outline:none;text-decoration:none;"
                />
              </div>
            </td>
          </tr>

          <!-- Main Copy -->
          <tr>
            <td style="padding:8px 32px 4px 32px;">
              <h1 style="margin:0 0 10px 0;font-size:22px;line-height:1.3;font-weight:800;color:#0F172A;letter-spacing:-0.3px;">
                Confirm your administrator email
              </h1>
              <p style="margin:0 0 16px 0;font-size:14.5px;line-height:1.55;color:#475569;">
                Hi <strong style="color:#0F172A;">${safeAdmin}</strong>, enter the 6-digit verification code below in your open browser tab to launch <strong style="color:#0F172A;">${safeFirm}</strong> on ProntoChat.
              </p>
            </td>
          </tr>

          <!-- High-Contrast OTP Code Block -->
          <tr>
            <td align="center" style="padding:8px 32px 20px 32px;">
              <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="background-color:#F8FAFC;border:2px solid ${brandHex};border-radius:14px;">
                <tr>
                  <td align="center" style="padding:22px 16px;">
                    <div style="font-size:11px;font-weight:700;text-transform:uppercase;letter-spacing:1.2px;color:#64748B;margin-bottom:8px;">
                      Verification Code
                    </div>
                    <div style="font-family:'SFMono-Regular',Consolas,'Liberation Mono',Menlo,monospace;font-size:36px;line-height:1.15;font-weight:800;letter-spacing:10px;color:#0F172A;padding-left:10px;">
                      ${safeOtp}
                    </div>
                    <div style="font-size:12px;color:#64748B;margin-top:10px;">
                      Valid for <strong>10 minutes</strong> &bull; One-time use
                    </div>
                  </td>
                </tr>
              </table>
            </td>
          </tr>

          <!-- Security Context Footer -->
          <tr>
            <td style="padding:0 32px 28px 32px;">
              <p style="margin:0;font-size:12.5px;line-height:1.55;color:#64748B;">
                Didn&rsquo;t request this code? You can safely ignore this message. No ProntoChat account or firm workspace is created until this verification code is entered.
              </p>
            </td>
          </tr>

          <!-- Bottom Bar -->
          <tr>
            <td style="padding:16px 32px;background-color:#F8FAFC;border-top:1px solid #E2E8F0;font-size:11.5px;color:#64748B;text-align:center;">
              Sent by ProntoChat Corporate Workspace Security &bull; Automated transactional message
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>`;

  return { subject, text, html };
}

async function sendViaResend({ to, subject, html, text }) {
  const apiKey = process.env.RESEND_API_KEY;
  if (!apiKey) {
    const err = new Error(
      'Email service is not configured yet: add RESEND_API_KEY to your Vercel environment variables.',
    );
    err.statusCode = 503;
    throw err;
  }

  const from = process.env.RESEND_FROM_EMAIL || 'ProntoChat <verify@mail-prontochat.com>';

  const response = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${apiKey}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      from,
      to: [to],
      subject,
      html,
      text,
    }),
  });

  let payload = {};
  try {
    payload = await response.json();
  } catch (_) {}

  if (!response.ok) {
    const rawMsg = (payload && (payload.message || payload.error)) || `HTTP ${response.status}`;
    const isSandboxRestriction =
      response.status === 403 && String(rawMsg).toLowerCase().includes('domain');
    const err = new Error(
      isSandboxRestriction
        ? `Resend sandbox restriction: ${rawMsg} (Verify your custom domain in Resend and set RESEND_FROM_EMAIL, or test using your Resend account email).`
        : `Failed to send verification email: ${rawMsg}`,
    );
    err.statusCode = response.status === 429 ? 429 : 502;
    throw err;
  }

  return payload;
}

async function assertEmailHasNoActiveFirm(app, db, cleanEmail) {
  let existingUser = null;
  try {
    existingUser = await admin.auth(app).getUserByEmail(cleanEmail);
  } catch (e) {
    if (e && e.code === 'auth/user-not-found') {
      return null;
    }
    throw e;
  }

  const membershipDoc = await db.collection('Memberships').doc(existingUser.uid).get();
  if (membershipDoc.exists) {
    const mData = membershipDoc.data() || {};
    const status = String(mData.status || '').toLowerCase();
    const firmId = String(mData.firmId || '');
    if (firmId && (status === 'active' || status === 'approved' || status === 'pending')) {
      const firmDoc = await db.collection('Firms').doc(firmId).get();
      if (firmDoc.exists) {
        const err = new Error(
          'This email is already associated with an active ProntoChat workspace. Sign in instead or register with a separate corporate admin email.',
        );
        err.statusCode = 409;
        throw err;
      }
    }
  }

  return existingUser;
}

async function handler(req, res) {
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
    const body = req.body || {};
    const action = String(body.action || '');

    // ── ACTION 1: SEND 6-DIGIT EMAIL OTP ─────────────────────────────────────
    if (action === 'sendOtp') {
      const emailCheck = validateCorporateEmail(body.email);
      if (!emailCheck.valid) {
        return res.status(400).json({ success: false, error: emailCheck.error });
      }
      const cleanEmail = emailCheck.email;
      const adminName = String(body.adminName || '').trim();
      const firmName = String(body.firmName || '').trim();
      const primaryColor = sanitizeBrandHex(body.primaryColor);

      if (firmName.length < 2 || firmName.length > 100) {
        return res.status(400).json({
          success: false,
          error: 'Firm name must be between 2 and 100 characters.',
        });
      }
      if (adminName.length < 2 || adminName.length > 80) {
        return res.status(400).json({
          success: false,
          error: 'Administrator name must be between 2 and 80 characters.',
        });
      }

      await assertEmailHasNoActiveFirm(app, db, cleanEmail);

      const secret = getHmacSecret();
      const emailHash = sha256Hex(cleanEmail);
      const otpDocRef = db.collection('EmailOtps').doc(emailHash);
      const now = Date.now();

      const existingSnap = await otpDocRef.get();
      let windowStart = now;
      let sendCount = 0;

      if (existingSnap.exists) {
        const prev = existingSnap.data() || {};
        const lastSentAt = Number(prev.lastSentAt || 0);
        if (lastSentAt && now - lastSentAt < OTP_RESEND_COOLDOWN_MS) {
          const retryAfterSeconds = Math.ceil((OTP_RESEND_COOLDOWN_MS - (now - lastSentAt)) / 1000);
          return res.status(429).json({
            success: false,
            error: `Please wait ${retryAfterSeconds}s before requesting another code.`,
            retryAfterSeconds,
          });
        }

        const prevWindow = Number(prev.windowStart || 0);
        if (prevWindow && now - prevWindow < OTP_HOURLY_WINDOW_MS) {
          windowStart = prevWindow;
          sendCount = Number(prev.sendCount || 0);
          if (sendCount >= OTP_MAX_SENDS_PER_HOUR) {
            return res.status(429).json({
              success: false,
              error: 'Maximum verification emails reached for this hour. Please try again later.',
            });
          }
        }
      }

      const otp = String(crypto.randomInt(100000, 1000000));
      const otpHash = hmacHex(secret, `${cleanEmail}:${otp}`);
      const expiresAt = now + OTP_TTL_MS;

      const bannerUrl = resolveBannerUrl({ req, primaryColor });
      const emailContent = buildVerificationEmail({
        otp,
        adminName,
        firmName,
        primaryColor,
        bannerUrl,
      });

      await sendViaResend({
        to: cleanEmail,
        subject: emailContent.subject,
        html: emailContent.html,
        text: emailContent.text,
      });

      await otpDocRef.set({
        emailHash,
        otpHash,
        attempts: 0,
        expiresAt,
        lastSentAt: now,
        windowStart,
        sendCount: sendCount + 1,
      });

      return res.status(200).json({
        success: true,
        expiresInSeconds: Math.floor(OTP_TTL_MS / 1000),
        cooldownSeconds: Math.floor(OTP_RESEND_COOLDOWN_MS / 1000),
      });
    }

    // ── ACTION 2: VERIFY 6-DIGIT EMAIL OTP ───────────────────────────────────
    if (action === 'verifyOtp') {
      const emailCheck = validateCorporateEmail(body.email);
      if (!emailCheck.valid) {
        return res.status(400).json({ success: false, error: emailCheck.error });
      }
      const cleanEmail = emailCheck.email;
      const otp = String(body.otp || '').trim();
      if (!/^\d{6}$/.test(otp)) {
        return res.status(400).json({
          success: false,
          error: 'Please enter the 6-digit numeric verification code.',
        });
      }

      const secret = getHmacSecret();
      const emailHash = sha256Hex(cleanEmail);
      const otpDocRef = db.collection('EmailOtps').doc(emailHash);
      const snap = await otpDocRef.get();

      if (!snap.exists) {
        return res.status(400).json({
          success: false,
          error: 'No active verification code found. Please request a new code.',
        });
      }

      const data = snap.data() || {};
      const now = Date.now();
      if (now > Number(data.expiresAt || 0)) {
        await otpDocRef.delete();
        return res.status(410).json({
          success: false,
          error: 'Verification code has expired. Please request a new code.',
        });
      }

      const attempts = Number(data.attempts || 0);
      if (attempts >= OTP_MAX_ATTEMPTS) {
        await otpDocRef.delete();
        return res.status(429).json({
          success: false,
          error: 'Too many incorrect attempts. Please request a new code.',
        });
      }

      const candidateHash = hmacHex(secret, `${cleanEmail}:${otp}`);
      const storedBuf = Buffer.from(String(data.otpHash || ''), 'hex');
      const candBuf = Buffer.from(candidateHash, 'hex');
      const matched =
        storedBuf.length > 0 &&
        storedBuf.length === candBuf.length &&
        crypto.timingSafeEqual(storedBuf, candBuf);

      if (!matched) {
        const nextAttempts = attempts + 1;
        if (nextAttempts >= OTP_MAX_ATTEMPTS) {
          await otpDocRef.delete();
          return res.status(429).json({
            success: false,
            error: 'Too many incorrect attempts. Please request a new verification code.',
          });
        }
        await otpDocRef.update({ attempts: nextAttempts });
        const remaining = OTP_MAX_ATTEMPTS - nextAttempts;
        return res.status(400).json({
          success: false,
          error: `Incorrect code. ${remaining} ${remaining === 1 ? 'attempt' : 'attempts'} remaining.`,
          remainingAttempts: remaining,
        });
      }

      // Burn single-use OTP record and issue stateless HMAC verification receipt
      await otpDocRef.delete();
      const verificationToken = createVerificationToken(secret, cleanEmail, now);

      return res.status(200).json({
        success: true,
        verified: true,
        verificationToken,
        expiresInSeconds: Math.floor(VERIFICATION_TOKEN_TTL_MS / 1000),
      });
    }

    // ── ACTION 3: ATOMIC AUTH + FIRM + CHANNELS PROVISIONING ─────────────────
    if (action === 'completeRegistration') {
      const emailCheck = validateCorporateEmail(body.email);
      if (!emailCheck.valid) {
        return res.status(400).json({ success: false, error: emailCheck.error });
      }
      const cleanEmail = emailCheck.email;
      const adminName = String(body.adminName || '').trim();
      const firmName = String(body.firmName || '').trim();
      const password = String(body.password || '');
      const primaryColor = sanitizeBrandHex(body.primaryColor);
      const rawTheme = String(body.themeId || 'calm').trim().toLowerCase();
      const themeId = ALLOWED_THEMES.has(rawTheme) ? rawTheme : 'calm';
      const termsAccepted = body.termsAccepted === true;

      if (!termsAccepted) {
        return res.status(400).json({
          success: false,
          error: 'You must accept the Terms of Service to register a firm.',
        });
      }
      if (firmName.length < 2 || firmName.length > 100) {
        return res.status(400).json({
          success: false,
          error: 'Firm name must be between 2 and 100 characters.',
        });
      }
      if (adminName.length < 2 || adminName.length > 80) {
        return res.status(400).json({
          success: false,
          error: 'Administrator name must be between 2 and 80 characters.',
        });
      }

      // Either validate stateless OTP verificationToken OR an already-verified Firebase Bearer token
      let authorizedByBearer = false;
      if (body.verificationToken) {
        const secret = getHmacSecret();
        const check = verifyVerificationToken(secret, body.verificationToken, cleanEmail);
        if (!check.valid) {
          return res.status(401).json({ success: false, error: check.error });
        }
      } else if (req.headers && (req.headers.authorization || req.headers.Authorization)) {
        const caller = await verifyBearerToken(req, app);
        if (!caller.email_verified || (caller.email || '').trim().toLowerCase() !== cleanEmail) {
          return res.status(403).json({
            success: false,
            error: 'Authenticated account email is not verified or does not match.',
          });
        }
        authorizedByBearer = true;
      } else {
        return res.status(401).json({
          success: false,
          error: 'Email verification required before completing firm registration.',
        });
      }

      if (!authorizedByBearer && password.length < 8) {
        return res.status(400).json({
          success: false,
          error: 'Password must be at least 8 characters.',
        });
      }

      const existingUser = await assertEmailHasNoActiveFirm(app, db, cleanEmail);

      let userRecord;
      if (existingUser) {
        const updatePayload = {
          displayName: adminName,
          emailVerified: true,
        };
        if (!authorizedByBearer && password.length >= 8) {
          updatePayload.password = password;
        }
        userRecord = await admin.auth(app).updateUser(existingUser.uid, updatePayload);
      } else {
        userRecord = await admin.auth(app).createUser({
          email: cleanEmail,
          password,
          displayName: adminName,
          emailVerified: true,
        });
      }

      const uid = userRecord.uid;
      const firmRef = db.collection('Firms').doc();
      const firmId = firmRef.id;
      const nowTs = admin.firestore.FieldValue.serverTimestamp();

      const batch = db.batch();

      // 1. Complete Firm document
      batch.set(firmRef, {
        name: firmName,
        primaryColor,
        themeId,
        ownerUid: uid,
        adminId: uid,
        plan: 'trial',
        status: 'active',
        seatLimit: 20,
        seatCount: 1,
        showLastSeen: true,
        showReadReceipts: true,
        notices: {
          leadsMayTargetBeyondOwnDepartment: true,
        },
        termsAcceptedAt: nowTs,
        createdAt: nowTs,
      });

      // 2. User profile document
      batch.set(
        db.collection('Users').doc(uid),
        {
          name: adminName,
          nameLower: adminName.toLowerCase(),
          email: cleanEmail,
          role: 'super_admin',
          ownedFirmId: firmId,
          firmIds: admin.firestore.FieldValue.arrayUnion(firmId),
          createdAt: nowTs,
          lastSeen: nowTs,
        },
        { merge: true },
      );

      // 3. Root Membership pointer
      batch.set(db.collection('Memberships').doc(uid), {
        uid,
        firmId,
        email: cleanEmail,
        status: 'active',
        role: 'admin',
        createdAt: nowTs,
        joinedAt: nowTs,
        approvedAt: nowTs,
      });

      // 4. Firm directory member document (includes uid & email, no third-party avatar leak)
      batch.set(firmRef.collection('members').doc(uid), {
        uid,
        name: adminName,
        email: cleanEmail,
        role: 'admin',
        status: 'active',
        avatarUrl: '',
        joinedAt: nowTs,
        createdAt: nowTs,
      });

      // 5. Default General Team Chat channel
      batch.set(firmRef.collection('conversations').doc(firmId), {
        type: 'general',
        name: 'General Team Chat',
        lastMessage: '',
        createdAt: nowTs,
        timestamp: nowTs,
      });

      // 6. Default #all-staff announcements channel
      batch.set(firmRef.collection('conversations').doc('all_staff'), {
        type: 'allStaff',
        name: 'All Staff',
        lastMessage: '',
        createdAt: nowTs,
        timestamp: nowTs,
      });

      await batch.commit();

      const customToken = await admin.auth(app).createCustomToken(uid);

      return res.status(200).json({
        success: true,
        firmId,
        uid,
        customToken,
      });
    }

    return res.status(400).json({
      success: false,
      error: `Unknown action '${action}'.`,
    });
  } catch (error) {
    const code = error.statusCode || 500;
    console.error('Serverless register-firm error:', error);
    return res.status(code).json({
      success: false,
      error: error.message || 'Internal Server Error',
    });
  }
}

handler.validateCorporateEmail = validateCorporateEmail;
handler.sanitizeBrandHex = sanitizeBrandHex;
handler.createVerificationToken = createVerificationToken;
handler.verifyVerificationToken = verifyVerificationToken;
handler.resolveBannerUrl = resolveBannerUrl;
handler.buildVerificationEmail = buildVerificationEmail;

module.exports = handler;
