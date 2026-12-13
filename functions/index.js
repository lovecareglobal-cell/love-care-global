// APK NOTE: FCM must send android: { channelId: 'love_care_alerts', sound: 'love_care_bell' }
// love_care_alerts is the channel PushService creates on the phone. love_care_bell is the sound file in res/raw.
// The functions below already send notification.title/body - Android will use
// AndroidManifest default sound (love_care_bell.mp3 in res/raw) for those.
// If you want per-message channel, add in each send():
//   android: { channelId: 'love_care_alerts', sound: 'love_care_bell', priority: 'high' }
// Website / PWA ignores android.channelId - it uses webpush instead. Both can live together.

// functions/index.js - Firebase Cloud Function
// Deploy:  cd functions  &&  npm install  &&  firebase deploy --only functions
//
// CLIENT NEW RULE:
// Pending = NOT verified email ONLY. CEO does NOT approve Client.
// Immediately emailVerified == true -> isApproved = true, canLogin = true, status = approved -> Login works straight.
// NURSE RULE UNCHANGED: Nurse still needs CEO approval.
//
// What it watches:
//   ceoRegistrationCenter/nurses/{uid}  -> "New Nurse: <name> - Tap to Approve / Reject"
//   ceoRegistrationCenter/clients/{uid} -> "New Client: <name> - Pending verification / Verified"
// Who gets it:
//   Topic 'ceo' - CEO phone subscribes in main.dart
const { onValueCreated, onValueWritten } = require('firebase-functions/v2/database');
const { onSchedule } = require('firebase-functions/v2/scheduler');
const admin = require('firebase-admin');
admin.initializeApp();
// ========== SECRETS - from Secret Manager, NEVER hardcode ==========
// You created these 5 in Secret Manager (Google Cloud):
//   ARKESEL_API_KEY, ARKESEL_SENDER_ID, TWILIO_SID, TWILIO_TOKEN, TWILIO_NUMBER
// If a secret is missing, SMS is skipped and the log says which one is missing.
// Legacy names (ARKESEL_SENDER, TWILIO_ACCOUNT_SID, TWILIO_AUTH_TOKEN, TWILIO_FROM_NUMBER)
// are still checked as fallback via process.env, so old deploys keep working.
const { defineSecret } = require('firebase-functions/params');
const arkeselKeySecret = defineSecret('ARKESEL_API_KEY');
const arkeselSenderSecret = defineSecret('ARKESEL_SENDER_ID');
// FIX 2026-12-11: Only Arkesel secrets are REQUIRED at deploy time.
// Twilio secrets do NOT exist yet (you have not bought a Twilio number / bundle approved).
// If Twilio secrets are in this list, `firebase deploy` FAILS in ~30s with
// "secret does not exist" and sendOtp never goes live - that is why deploy was red.
// Twilio is still read via process.env fallback below, so when you later create
// TWILIO_SID / TWILIO_TOKEN / TWILIO_NUMBER in Secret Manager it will work
// without another index.js change. Do NOT add them back to this list until they exist.
// TWILIO secrets are NOT defined with defineSecret() on purpose.
// If they are defined at all, `firebase deploy` STOPS with:
// "In non-interactive mode but have no value for the secret TWILIO_SID"
// and sendOtp never deploys. Twilio is read only from process.env below.
// Add Twilio secret definitions back ONLY after you have created those secrets
// in Secret Manager AND bought a Twilio number.
const ALL_SMS_SECRETS = [arkeselKeySecret, arkeselSenderSecret];
function secretValue(sec, ...envNames) {
  try { const v = sec && sec.value ? sec.value() : ''; if (v) return v; } catch (_) {}
  for (const n of envNames) { if (process.env[n]) return process.env[n]; }
  return '';
}
function getSmsSecrets() {
  return {
    arkeselKey: secretValue(arkeselKeySecret, 'ARKESEL_API_KEY'),
    arkeselSender: secretValue(arkeselSenderSecret, 'ARKESEL_SENDER_ID', 'ARKESEL_SENDER') || 'Lovecare',
    twilioSid: process.env.TWILIO_SID || process.env.TWILIO_ACCOUNT_SID || '',
    twilioToken: process.env.TWILIO_TOKEN || process.env.TWILIO_AUTH_TOKEN || '',
    twilioFrom: process.env.TWILIO_NUMBER || process.env.TWILIO_FROM_NUMBER || '',
  };
}

async function sendToCeo(title, body, type) {
  const message = {
    topic: 'ceo',
    notification: { title, body },
    data: { type: type, url: '/love-care-global/#/ceo-dashboard' },
    android: { priority: 'high', notification: { channelId: 'love_care_alerts', sound: 'love_care_bell' } },
    webpush: {
      notification: { title, body, icon: '/icons/Icon-192.png' },
      fcmOptions: { link: '/love-care-global/#/ceo-dashboard' },
    },
  };
  try {
    await admin.messaging().send(message);
    console.log('Push sent to ceo:', title);
  } catch (e) {
    console.error('Push failed:', e);
  }
}

exports.onNewNurse = onValueCreated(
  { ref: 'ceoRegistrationCenter/nurses/{uid}', region: 'us-central1' },
  async (event) => {
    const v = event.data.val() || {};
    const name = v.fullName || v.name || v.displayName || v.username || 'New Nurse';
    await sendToCeo('New Nurse Registered', name + ' - Tap to Approve / Reject', 'nurse');
  }
);

exports.onNewClient = onValueCreated(
  { ref: 'ceoRegistrationCenter/clients/{uid}', region: 'us-central1' },
  async (event) => {
    const v = event.data.val() || {};
    const name = v.fullName || v.name || v.displayName || v.clientName || v.username || 'New Client';
    // NEW: Tell CEO if client is still Pending (not verified) or already Verified
    const verified = v.emailVerified === true;
    const label = verified ? 'Verified - Can login now, no CEO approval needed' : 'Pending - Not verified email yet';
    await sendToCeo('New Client Registered', name + ' - ' + label, 'client');
  }
);

// ---------- NURSE + CLIENT PUSH - FIXED ----------
// WHY CLOSED-APP SOUND NEVER CAME:
//  1. Old code sent to topic 'user_<uid>', but the app only subscribes to topic 'ceo'.
//     Topic pushes to a topic nobody joined are dropped by FCM.
//     FIX (app side, one line in main.dart _setupFCM after login):
//       await FirebaseMessaging.instance.subscribeToTopic('user_' + uid);
//     PushService.init(uid) in nurse_dashboard / my_bookings now also does this.
//  2. Old sends had no android.channelId / sound, so even a delivered push was silent.
//     Now every booking push carries android { priority high, channelId love_care_alerts, sound love_care_bell }
//     + data { step, bookingId, to, status } so the phone plays the right Love Care sound.
//  3. Old code fired BOTH onNewBookingForNurse AND onBookingStatusForClient on create,
//     so the CLIENT got pushed for their own booking. Now one handler, direction by lastChangedBy:
//       lastChangedBy == 'client' -> push to NURSE only
//       lastChangedBy == 'nurse'  -> push to CLIENT only
//       missing lastChangedBy (old bookings) -> pending/new -> nurse, anything else -> client
const STEP = { pending: 0, accepted: 1, on_the_way: 2, arrived: 2, in_progress: 3, work_done_by_nurse: 3, client_confirmed_finished: 4, cash_confirmed: 5, cash_received_by_nurse: 5, completed: 5, rejected_by_nurse: 1, cancelled: 1, cancelled_by_client: 1 };

// ========== SMS - ONLY 4 SMS, NOTHING ELSE ==========
// 1. Pending -> NURSE only
// 2. Journey (on_the_way) -> CLIENT only
// 3. Arrival (arrived) -> CLIENT only
// 4. Timer complete (expectedEndAt reached) -> CLIENT only, with full period + booking id
// NO SMS for accepted, cash, rate, rejected, cancelled.
// Worldwide: +233 -> Arkesel (cheap Ghana), everything else -> Twilio (global).
// Env / Secrets (Firebase Secret Manager or functions config, NEVER hardcode):
//   ARKESEL_API_KEY, ARKESEL_SENDER_ID (= Lovecare), TWILIO_SID, TWILIO_TOKEN, TWILIO_NUMBER
//   Legacy fallbacks also checked: ARKESEL_SENDER, TWILIO_ACCOUNT_SID, TWILIO_AUTH_TOKEN, TWILIO_FROM_NUMBER
// Deploy secrets: firebase functions:secrets:set ARKESEL_API_KEY  (same for others)
// Each SMS is sent once per booking per stage. Flag is saved on bookings/{id}:
//   smsPendingSent, smsJourneySent, smsArrivedSent, smsWorkDoneSent
function normPhone(raw) {
  if (!raw) return '';
  let p = String(raw).trim().replace(/[\s\-()]/g, '');
  if (!p) return '';
  if (p.startsWith('+')) return p;
  if (p.startsWith('00')) return '+' + p.slice(2);
  if (p.startsWith('233')) return '+' + p;
  if (p.startsWith('0') && p.length >= 10) return '+233' + p.slice(1);
  if (/^\d{10}$/.test(p)) return '+233' + p;
  if (/^\d{9}$/.test(p)) return '+233' + p;
  return '+' + p;
}
function fmtTime(ms) {
  if (!ms) return '';
  const d = new Date(Number(ms));
  if (isNaN(d.getTime())) return '';
  let h = d.getHours(); const m = d.getMinutes();
  const ap = h >= 12 ? 'PM' : 'AM'; h = h % 12; if (h === 0) h = 12;
  return h + ':' + String(m).padStart(2, '0') + ' ' + ap;
}
function bookingPeriod(b) {
  const startMs = Number(b.startWorkAt || b.workStartedAt || b.startAt || b.acceptedAt || b.createdAt || 0) || 0;
  let endMs = Number(b.expectedEndAt || b.endAt || b.endTimeMs || b.timerEndAt || 0) || 0;
  const days = Number(b.days || b.durationDays || 1) || 1;
  if (!endMs && startMs) endMs = startMs + days * 24 * 60 * 60 * 1000;
  if (!startMs || !endMs) return '';
  const durMs = Math.max(0, endMs - startMs);
  const durDays = Math.round(durMs / (24 * 60 * 60 * 1000));
  const durHrs = Math.round(durMs / (60 * 60 * 1000));
  let dur = '';
  if (durDays >= 1 && durMs % (24 * 60 * 60 * 1000) === 0) dur = durDays + (durDays === 1 ? ' day' : ' days');
  else if (durHrs >= 1) dur = durHrs + (durHrs === 1 ? ' hour' : ' hours');
  else dur = Math.max(1, Math.round(durMs / (60 * 1000))) + ' mins';
  const s = fmtTime(startMs); const e = fmtTime(endMs);
  if (s && e) return s + ' - ' + e + ', ' + dur;
  return dur;
}
function endMsOf(b) {
  const startMs = Number(b.startWorkAt || b.workStartedAt || b.startAt || b.acceptedAt || b.createdAt || 0) || 0;
  let endMs = Number(b.expectedEndAt || b.endAt || b.endTimeMs || b.timerEndAt || 0) || 0;
  const days = Number(b.days || b.durationDays || 1) || 1;
  if (!endMs && startMs) endMs = startMs + days * 24 * 60 * 60 * 1000;
  return endMs;
}
async function phoneFor(b, who) {
  // FIX 2026-12-13 (Problem 1): NEVER trust a phone that could be the other side's.
  // Old bug: if nurseId was missing/wrong, or nurses/<nurseId> had no phone,
  // the lookup fell through to users/<uid> / Auth and could return the CLIENT's
  // phone - so the "New booking, accept it" SMS went to the client, not the nurse.
  // New rule: nurse phone ONLY from nurse fields or nurses/<nurseId>.
  // Client phone ONLY from client fields or clients/<clientId>.
  // If the nurseId == clientId (bad booking), or the nurse has no phone on file,
  // return '' and DO NOT send - a wrong-person SMS is worse than no SMS.
  const nurseId = b.nurseId || b.nurseUid || '';
  const clientId = b.clientId || b.clientUid || b.userId || '';
  if (who === 'nurse' && nurseId && clientId && String(nurseId) === String(clientId)) {
    console.log('SMS BLOCKED: nurseId == clientId, booking', b.bookingId || '', '- would have SMSed the client as nurse');
    return '';
  }
  const keys = who === 'nurse'
    ? ['nursePhone', 'nursePhoneNumber', 'nurseMobile', 'nursePhoneE164']
    : ['clientPhone', 'clientPhoneNumber', 'clientMobile', 'clientPhoneE164', 'phone'];
  for (const k of keys) { const v = normPhone(b[k]); if (v) return v; }
  const uid = who === 'nurse' ? nurseId : clientId;
  if (!uid) return '';
  const db = admin.database();
  // Nurse: ONLY nurse-side nodes. Client: ONLY client-side nodes.
  // No users/<uid>, no Auth fallback - that was the bug that SMSed the client.
  // Registration phone is checked in every place registration can save it:
  // nurses/<uid> (approved), nurse_registrations/<uid>, ceoRegistrationCenter/nurses/<uid>,
  // pending_nurses/<uid>, nurseApplications/<uid> - all nurse-only, never client.
  const bases = who === 'nurse'
    ? ['nurses/' + uid, 'nurse_registrations/' + uid, 'ceoRegistrationCenter/nurses/' + uid, 'pending_nurses/' + uid, 'nurseApplications/' + uid, 'verified_nurses/' + uid]
    : ['clients/' + uid, 'client_registrations/' + uid, 'ceoRegistrationCenter/clients/' + uid, 'pending_clients/' + uid, 'verified_clients/' + uid];
  for (const p of bases) {
    try {
      const snap = await db.ref(p).get();
      if (snap.exists()) {
        const v = snap.val() || {};
        const ph = normPhone(v.phone || v.phoneNumber || v.phoneE164 || v.mobile || v.mobileNumber || v.contact || v.telephone || v.whatsapp || v.whatsApp);
        if (ph) return ph;
      }
    } catch (_) {}
  }
  console.log('SMS skipped: no', who, 'phone on file for', uid, 'booking', b.bookingId || '');
  return '';
}
function smsOptedOut(b, who) {
  if (b.smsOptIn === false) return true;
  if (who === 'nurse' && (b.nurseSmsOptIn === false || b.nurseSmsEnabled === false)) return true;
  if (who === 'client' && (b.clientSmsOptIn === false || b.clientSmsEnabled === false)) return true;
  if (b.smsStopped === true) return true;
  return false;
}
async function sendSmsWorldwide(phone, text) {
  const to = normPhone(phone);
  if (!to || !text) return false;
  const S = getSmsSecrets();
  try {
    if (to.startsWith('+233')) {
      if (!S.arkeselKey) { console.log('SMS skipped: ARKESEL_API_KEY secret not set, would send to', to, text); return false; }
      const res = await fetch('https://sms.arkesel.com/api/v2/sms/send', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'api-key': S.arkeselKey },
        body: JSON.stringify({ sender: S.arkeselSender, message: text, recipients: [to] }),
      });
      const j = await res.json().catch(() => ({}));
      console.log('Arkesel SMS to', to, 'sender', S.arkeselSender, 'status', res.status, JSON.stringify(j).slice(0, 400));
      return res.ok;
    }
    if (!S.twilioSid || !S.twilioToken || !S.twilioFrom) { console.log('SMS skipped: TWILIO_SID / TWILIO_TOKEN / TWILIO_NUMBER secret not set, would send to', to, text); return false; }
    const params = new URLSearchParams({ To: to, From: S.twilioFrom, Body: text });
    const res = await fetch('https://api.twilio.com/2010-04-01/Accounts/' + S.twilioSid + '/Messages.json', {
      method: 'POST',
      headers: { Authorization: 'Basic ' + Buffer.from(S.twilioSid + ':' + S.twilioToken).toString('base64'), 'Content-Type': 'application/x-www-form-urlencoded' },
      body: params.toString(),
    });
    const j = await res.text().catch(() => '');
    console.log('Twilio SMS to', to, 'from', S.twilioFrom, 'status', res.status, j.slice(0, 400));
    return res.ok;
  } catch (e) { console.error('SMS send failed to', to, e); return false; }
}
async function sendSmsOnce(bookingId, b, flag, who, text) {
  if (b[flag] === true) return false;
  if (smsOptedOut(b, who)) { console.log('SMS skipped opt-out', flag, bookingId); return false; }
  const phone = await phoneFor(b, who);
  if (!phone) { console.log('SMS skipped no phone', flag, bookingId); return false; }
  const ok = await sendSmsWorldwide(phone, text);
  if (ok) {
    try { await admin.database().ref('bookings/' + bookingId).update({ [flag]: true, [flag + 'At']: Date.now() }); } catch (_) {}
  }
  return ok;
}


async function fcmTokenFor(uid) {
  if (!uid) return '';
  const db = admin.database();
  for (const base of ['users/' + uid, 'nurses/' + uid, 'clients/' + uid]) {
    try {
      const snap = await db.ref(base).get();
      if (snap.exists()) {
        const v = snap.val() || {};
        const t = v.fcmToken || v.fcm_token || v.pushToken || v.deviceToken || '';
        if (t) return String(t);
      }
    } catch (_) {}
  }
  return '';
}
async function sendBookingPush(topic, title, body, data) {
  // CLOSED-APP FIX: topic alone fails when the other phone has not re-opened
  // the app since install / token refresh (topic subscription is lost).
  // So send to BOTH: the saved device token (works even when app is closed /
  // killed, Android plays love_care_bell from the channel) AND the topic.
  const msg = {
    notification: { title, body },
    data: { type: 'booking', bookingId: String(data.bookingId || ''), step: String(data.step || 0), to: data.to || '', status: data.status || '', url: data.url || '/love-care-global/#/nurse-dashboard' },
    android: { priority: 'high', notification: { channelId: 'love_care_alerts', sound: 'love_care_bell' } },
    apns: { payload: { aps: { sound: 'default', 'content-available': 1 } } },
    webpush: { notification: { title, body, icon: '/icons/Icon-192.png' }, fcmOptions: { link: data.url || '/love-care-global/#/nurse-dashboard' } },
  };
  try { await admin.messaging().send({ ...msg, topic }); console.log('Booking push sent to topic', topic, title); } catch (e) { console.error('Booking push to topic failed:', e.message); }
  // Token: topic is 'user_<uid>' - extract uid and look up saved token.
  const uid = String(topic || '').startsWith('user_') ? String(topic).slice(5) : '';
  const token = await fcmTokenFor(uid);
  if (token) {
    try { await admin.messaging().send({ ...msg, token }); console.log('Booking push sent to token for', uid, title); } catch (e) { console.error('Booking push to token failed:', e.message); }
  } else { console.log('Booking push: no saved fcmToken for', uid, '- topic only'); }
}

exports.onBookingChanged = onValueWritten(
  { ref: 'bookings/{bookingId}', region: 'us-central1', secrets: ALL_SMS_SECRETS },
  async (event) => {
    const after = (event.data && event.data.after) ? event.data.after.val() : null;
    const before = (event.data && event.data.before) ? event.data.before.val() : null;
    if (!after) return;
    const newStatus = String(after.status || 'pending').toLowerCase();
    const oldStatus = before ? String(before.status || '') : '';
    const bookingId = event.params.bookingId;
    const nurseName = after.nurseName || after.nurseFullName || 'Your nurse';
    // --- SMS: ONLY 4 SMS. Push still only on status change. SMS has its own dedupe flags. ---
    // Pending -> nurse (on create OR on status -> pending)
    if ((before === null || oldStatus !== 'pending') && newStatus === 'pending') {
      await sendSmsOnce(bookingId, after, 'smsPendingSent', 'nurse', 'Love Care: New booking ' + bookingId + '. Open app to accept. Reply STOP to stop.');
    }
    // Journey -> client (on_the_way)
    const journeyChanged = before ? (String(after.journeyUpdate || '') !== String(before.journeyUpdate || '') || String(after.proximityMessage || '') !== String(before.proximityMessage || '')) : false;
    if (newStatus === 'on_the_way' || (journeyChanged && String(after.journeyUpdate || after.proximityMessage || '').toLowerCase().includes('way'))) {
      if (oldStatus !== 'on_the_way' || journeyChanged) {
        await sendSmsOnce(bookingId, after, 'smsJourneySent', 'client', 'Love Care: ' + nurseName + ' is on the way. Booking ' + bookingId + '.');
      }
    }
    // Arrival -> client
    if (newStatus === 'arrived' && oldStatus !== 'arrived') {
      await sendSmsOnce(bookingId, after, 'smsArrivedSent', 'client', 'Love Care: ' + nurseName + ' has arrived. Booking ' + bookingId + '.');
    }
    // Rating landed with NO status change (status already cash_confirmed/completed):
    // do NOT return here - the Cash+Rated branch below must still fire once.
    const _ratingJustLanded = (before ? (before.rated !== true && Number(before.rating || 0) <= 0) : false) && (after.rated === true || Number(after.rating || 0) > 0);
    const _cashAlready = after.cash_confirmed === true || after.cashConfirmed === true || after.cash80Confirmed === true || after.cashReceived === true || after.cashPaid === true || newStatus === 'completed';
    if (newStatus === oldStatus && !journeyChanged && !(_ratingJustLanded && _cashAlready)) return; // no step change, no push
    // THE ONLY 7 SOUNDS. Nothing else rings. Direction is by STEP, not by who tapped.
    // 1 pending (client) -> NURSE | 2 accepted (nurse) -> CLIENT | 3 arrived (nurse) -> CLIENT
    // 4 in_progress / Start Work (nurse) -> CLIENT, confirm starts timer
    // 5 work_done_by_nurse (nurse) -> CLIENT, client confirms
    // 6 cash_confirmed (client) -> NURSE, nurse confirms payment received
    // 7 completed + rated (client) -> NURSE, rating marked green
    // NOT pushed: on_the_way, client_confirmed_finished, rejected, cancelled - no sound.
    const nurseId = after.nurseId || after.nurseUid || null;
    const clientId = after.clientId || after.clientUid || after.userId || null;
    const clientName = after.clientName || after.clientFullName || 'A Client';
    const nurseName2 = after.nurseName || after.nurseFullName || 'Your nurse';
    const step = STEP[newStatus] ?? 0;
    const isRated = after.rated === true || Number(after.rating || 0) > 0;
    // NEW RULE 2026-12-13 - merged into existing file, nothing else changed:
    //   TO NURSE : ONLY Pending green + Cash+Rated green (BOTH together)
    //   TO CLIENT: ONLY Accepted + Arrived + Start Work + Work Done green
    //   Client OK -> nobody. Cash Confirmed ALONE -> nobody (wait for rating).
    //   Completed without rating -> nobody. Completed WITH rating, after cash
    //   -> nurse, because that is the moment the Cash+Rated ball turns green.
    const PUSH7 = {
      pending: { to: 'nurse', title: 'New Job Offer / Booking', body: clientName + ' sent you a booking - Tap to view' },
      accepted: { to: 'client', title: 'Booking Accepted', body: 'A nurse accepted your booking - Tap to view' },
      arrived: { to: 'client', title: 'Nurse Arrived', body: 'Your nurse has arrived - Tap to view' },
      in_progress: { to: 'client', title: 'Nurse Says Work Started', body: 'Confirm work started - timer starts - Tap to view' },
      work_done_by_nurse: { to: 'client', title: 'Nurse Says Work Done', body: 'Confirm work is done - Tap to view' },
      completed: { to: 'nurse', title: 'Cash Paid + Rated', body: 'Client paid your cash and rated you - Cash + Rated marked green - Tap to view' },
    };
    const nurseIdCheck = () => !!(after.nurseId || after.nurseUid);
    const cashDone = after.cash_confirmed === true || after.cashConfirmed === true || after.cash80Confirmed === true || after.cashReceived === true || after.cashPaid === true || Number(after.cash80Paid || 0) > 0 || String(after.status || '').toLowerCase() === 'completed';
    const ratedNow = before ? (before.rated !== true && Number(before.rating || 0) <= 0) : false;
    // Rating landed while status was already cash_confirmed/completed (no status change):
    // that is still the Cash+Rated ball turning green -> nurse gets this ONE push.
    if (newStatus === oldStatus && !journeyChanged && ratedNow && isRated && cashDone && (newStatus === 'cash_confirmed' || newStatus === 'completed')) {
      if (!nurseIdCheck()) return;
      await sendBookingPush('user_' + (after.nurseId || after.nurseUid), 'Cash Paid + Rated', 'Client paid your cash and rated you - Cash + Rated marked green - Tap to view', { bookingId, step: 5, to: 'nurse', status: 'completed', url: '/love-care-global/#/nurse-dashboard' });
      return;
    }
    const rule = PUSH7[newStatus];
    if (!rule) return; // any other status: silent. This now also silences cash_confirmed alone.
    if (newStatus === 'completed' && (!isRated || !cashDone)) return; // completed without rating, or without cash = no nurse push yet
    if (rule.to === 'nurse') {
      if (!nurseId) return;
      await sendBookingPush('user_' + nurseId, rule.title, rule.body, { bookingId, step, to: 'nurse', status: newStatus, url: '/love-care-global/#/nurse-dashboard' });
    } else {
      if (!clientId) return;
      await sendBookingPush('user_' + clientId, rule.title, rule.body, { bookingId, step, to: 'client', status: newStatus, url: '/love-care-global/#/client-dashboard' });
    }
  }
);

// ========== TIMER COMPLETE -> CLIENT SMS (AUTOMATIC, LIVE) ==========
// Runs every 1 minute. Server is the timer, not the phone, so it fires even if both apps are closed.
// Condition: expectedEndAt reached, timer started, not already sent, not cancelled / completed / cash.
// It does NOT change status - nurse still presses Work Done, client still confirms. It only sends the SMS
// with the COMPLETE period + booking id, and marks smsWorkDoneSent so it never resends.
exports.checkBookingTimers = onSchedule(
  { schedule: 'every 1 minutes', region: 'us-central1', timeoutSeconds: 120, secrets: ALL_SMS_SECRETS },
  async () => {
    const db = admin.database();
    const now = Date.now();
    let snap;
    try { snap = await db.ref('bookings').orderByChild('expectedEndAt').endAt(now).limitToLast(200).get(); } catch (e) { console.error('Timer scan failed', e); return; }
    if (!snap.exists()) return;
    const val = snap.val() || {};
    for (const bookingId of Object.keys(val)) {
      const b = val[bookingId] || {};
      if (b.smsWorkDoneSent === true) continue;
      const st = String(b.status || '').toLowerCase();
      if (['cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'completed', 'cash_received_by_nurse', 'cash_confirmed'].includes(st)) continue;
      const endMs = endMsOf(b);
      if (!endMs || endMs > now) continue;
      const startMs = Number(b.startWorkAt || b.workStartedAt || b.startAt || b.acceptedAt || b.createdAt || 0) || 0;
      if (!startMs) continue;
      const period = bookingPeriod(b);
      const text = period
        ? 'Love Care: Booking ' + bookingId + ' complete. ' + period + '. Work done. Confirm in app.'
        : 'Love Care: Booking ' + bookingId + ' complete. Work done. Confirm in app.';
      await sendSmsOnce(bookingId, b, 'smsWorkDoneSent', 'client', text);
    }
  }
);

exports.onNewJobOffer = onValueCreated(
  { ref: 'jobOffers/{offerId}', region: 'us-central1' },
  async (event) => {
    const v = event.data.val() || {};
    const nurseId = v.nurseId || v.nurseUid || null;
    const title = 'New Job Offer';
    const body = (v.clientName || 'A Client') + ' sent you a job offer - Tap to view';
    if (nurseId) await sendBookingPush('user_' + nurseId, title, body, { bookingId: event.params.offerId, step: 0, to: 'nurse', status: 'pending', url: '/love-care-global/#/my-job-offer' });
    else await sendBookingPush('nurses', title, body, { bookingId: event.params.offerId, step: 0, to: 'nurse', status: 'pending', url: '/love-care-global/#/my-job-offer' });
  }
);

exports.onNewChatMessage = onValueCreated(
  { ref: 'chatMessages/{msgId}', region: 'us-central1' },
  async (event) => {
    const v = event.data.val() || {};
    const toId = v.toId || v.receiverId || v.toUid || null;
    if (!toId) return;
    const title = 'New Message';
    const body = (v.senderName || 'Someone') + ': ' + String(v.text || v.message || 'Sent you a message').substring(0, 80);
    try {
      await admin.messaging().send({
        topic: 'user_' + toId,
        notification: { title, body },
        data: { type: 'message', url: '/love-care-global/#/chat-room' },
        android: { priority: 'high', notification: { channelId: 'love_care_alerts', sound: 'love_care_bell' } },
        webpush: { notification: { title, body, icon: '/icons/Icon-192.png' } },
      });
    } catch (e) { console.error('Chat push failed:', e); }
  }
);

// ========== COMPLETE DELETE ==========
const { onCall, HttpsError } = require('firebase-functions/v2/https');

function sanitizeEmailKey(email) {
  return String(email || '').toLowerCase().replace(/[\.#\$@\[\]]/g, '_');
}

exports.deleteAuthUser = onCall(
  { region: 'us-central1' },
  async (request) => {
    const data = request.data || {};
    const uid = String(data.uid || '').trim();
    const email = String(data.email || '').toLowerCase().trim();
    const emailKey = sanitizeEmailKey(email);
    if (!uid && !email) throw new HttpsError('invalid-argument', 'uid or email required');
    let targetUid = uid;
    let targetEmail = email;
    try {
      if (targetUid) {
        const u = await admin.auth().getUser(targetUid);
        targetEmail = (u.email || targetEmail || '').toLowerCase();
      } else if (targetEmail) {
        const u = await admin.auth().getUserByEmail(targetEmail);
        targetUid = u.uid;
      }
    } catch (e) {
      console.log('Auth lookup: user not found or already deleted:', e.message);
    }
    let authDeleted = false;
    if (targetUid) {
      try {
        await admin.auth().deleteUser(targetUid);
        authDeleted = true;
        console.log('Auth deleted:', targetUid, targetEmail);
      } catch (e) {
        if (e.code === 'auth/user-not-found') authDeleted = true;
        else { console.error('Auth delete failed:', e); throw new HttpsError('internal', 'Auth delete failed: ' + e.message); }
      }
    }
    const db = admin.database();
    const rtdbBases = [
      'nurses', 'pending_nurses', 'pendingNurses', 'allNurses',
      'nurse_registrations', 'nurseApplications', 'nurseUsers',
      'ceoNurseUpdates', 'verified_nurses', 'nurseProfiles',
      'onlineNurses', 'nursePresence', 'nurseLocations',
      'clients', 'client_registrations', 'allClients', 'clientUsers',
      'ceoClientUpdates', 'verified_clients', 'onlineClients',
      'clientPresence', 'pending_clients', 'pendingClients',
      'pendingClientRegistrations', 'registrations',
    ];
    const indexPaths = [];
    if (targetUid) {
      indexPaths.push('allowedNursesByUid/' + targetUid, 'allowedClientsByUid/' + targetUid, 'allowedNurses/' + targetUid, 'allowedClients/' + targetUid, 'users/' + targetUid);
    }
    if (emailKey) {
      indexPaths.push('allowedNurses/' + emailKey, 'allowedClients/' + emailKey, 'nursesByEmail/' + emailKey, 'clientsByEmail/' + emailKey, 'registeredEmails/' + emailKey, 'usedEmails/' + emailKey, 'registered_emails/' + emailKey, 'used_emails/' + emailKey, 'emailIndex/' + emailKey, 'emails/' + emailKey, 'emailToUid/' + emailKey, 'usersByEmail/' + emailKey, 'nurseEmails/' + emailKey, 'clientEmails/' + emailKey, 'users/' + emailKey);
    }
    if (targetEmail) {
      indexPaths.push('registeredEmails/' + targetEmail, 'usedEmails/' + targetEmail, 'emailToUid/' + targetEmail, 'usersByEmail/' + targetEmail);
    }
    try {
      for (const base of rtdbBases) {
        if (targetUid) await db.ref(base + '/' + targetUid).remove().catch(() => {});
        if (emailKey) await db.ref(base + '/' + emailKey).remove().catch(() => {});
      }
      if (targetUid) {
        await db.ref('ceoRegistrationCenter/nurses/' + targetUid).remove().catch(() => {});
        await db.ref('ceoRegistrationCenter/clients/' + targetUid).remove().catch(() => {});
      }
      for (const p of indexPaths) await db.ref(p).remove().catch(() => {});
      for (const base of ['nurses', 'pending_nurses', 'nurse_registrations', 'clients', 'client_registrations', 'ceoRegistrationCenter/nurses', 'ceoRegistrationCenter/clients']) {
        try {
          const snap = await db.ref(base).get();
          if (snap.exists()) {
            const val = snap.val();
            for (const k of Object.keys(val)) {
              const v = val[k] || {};
              const e2 = String(v.email || v.clientEmail || v.emailAddress || '').toLowerCase();
              if (targetEmail && e2 && e2 === targetEmail) await db.ref(base + '/' + k).remove().catch(() => {});
            }
          }
        } catch (_) {}
      }
    } catch (e) { console.error('RTDB cleanup failed (non-fatal):', e); }
    try {
      const fs = admin.firestore();
      const colls = ['nurses', 'nurse_registrations', 'ceo_registration', 'pending_nurses', 'nurseApplications', 'allNurses', 'nurseUsers', 'clients', 'client_registrations', 'pending_clients', 'clientApplications', 'allClients', 'clientUsers', 'users', 'registeredEmails', 'usedEmails', 'usersByEmail', 'emailIndex', 'nursesByEmail', 'clientsByEmail'];
      for (const coll of colls) {
        if (targetUid) await fs.collection(coll).doc(targetUid).delete().catch(() => {});
        if (emailKey) await fs.collection(coll).doc(emailKey).delete().catch(() => {});
        if (targetEmail) await fs.collection(coll).doc(targetEmail).delete().catch(() => {});
      }
    } catch (e) { console.error('Firestore cleanup failed (non-fatal):', e); }
    try {
      const bucket = admin.storage().bucket();
      if (targetUid) {
        await bucket.deleteFiles({ prefix: 'nurses/' + targetUid + '/' }).catch(() => {});
        await bucket.deleteFiles({ prefix: 'clients/' + targetUid + '/' }).catch(() => {});
        await bucket.deleteFiles({ prefix: 'ceo_registration/' + targetUid + '/' }).catch(() => {});
        try {
          const [files] = await bucket.getFiles({ prefix: 'uploads/', maxResults: 1000 });
          for (const f of files) {
            if (f.name.includes(targetUid) || (targetEmail && f.name.toLowerCase().includes(targetEmail))) await f.delete().catch(() => {});
          }
        } catch (_) {}
      }
    } catch (e) { console.error('Storage cleanup failed (non-fatal):', e); }
    return { ok: true, authDeleted, uid: targetUid, email: targetEmail, message: 'Deleted Auth + DB indexes for ' + targetEmail };
  }
);

// ========== WIPE ALL ==========
exports.wipeAllAuthAndStorage = onCall(
  { region: 'us-central1', timeoutSeconds: 540 },
  async (request) => {
    const keepEmail = String((request.data || {}).keepEmail || '').toLowerCase().trim();
    let authDeleted = 0; let authKept = 0;
    let nextPageToken;
    do {
      const list = await admin.auth().listUsers(1000, nextPageToken);
      for (const u of list.users) {
        const em = String(u.email || '').toLowerCase();
        if (keepEmail && em === keepEmail) { authKept++; continue; }
        try { await admin.auth().deleteUser(u.uid); authDeleted++; } catch (_) {}
      }
      nextPageToken = list.pageToken;
    } while (nextPageToken);
    let storageDeleted = 0;
    try {
      const bucket = admin.storage().bucket();
      const [files] = await bucket.getFiles({ maxResults: 1000 });
      for (const f of files) { try { await f.delete(); storageDeleted++; } catch (_) {} }
    } catch (e) { console.error('Storage wipe failed:', e); }
    try {
      const db = admin.database();
      const roots = ['nurses','pending_nurses','pendingNurses','allNurses','nurse_registrations','nurseApplications','nurseUsers','ceoNurseUpdates','ceoRegistrationCenter','verified_nurses','allowedNurses','allowedNursesByUid','nursesByEmail','nurseProfiles','onlineNurses','nursePresence','nurseLocations','clients','client_registrations','allClients','clientUsers','ceoClientUpdates','verified_clients','allowedClients','allowedClientsByUid','pending_clients','pendingClients','pendingClientRegistrations','clientsByEmail','onlineClients','clientPresence','clientBookings','bookings','registrations','registeredEmails','usedEmails','emailIndex','emails','emailToUid','usersByEmail','nursesByEmail','clientsByEmail','usernames','nurseUsernames','clientUsernames','phones','nursePhones','clientPhones','users','nursingPins','usedPins','jobOffers','chatMessages'];
      for (const r of roots) await db.ref(r).remove().catch(()=>{});
    } catch (e) { console.error('RTDB wipe failed:', e); }
    try {
      const fs = admin.firestore();
      const colls = ['nurses','nurse_registrations','ceo_registration','pending_nurses','nurseApplications','allNurses','nurseUsers','clients','client_registrations','pending_clients','clientApplications','allClients','clientUsers','users','registeredEmails','usedEmails','usersByEmail'];
      for (const c of colls) {
        const snap = await fs.collection(c).limit(500).get();
        for (const d of snap.docs) await d.reference.delete().catch(()=>{});
      }
    } catch (e) { console.error('Firestore wipe failed:', e); }
    return { ok: true, authDeleted, authKept, storageDeleted, message: 'Deleted ' + authDeleted + ' Auth users, kept ' + authKept + ', deleted ' + storageDeleted + ' Storage files' };
  }
);

// ========== RECOVER ORPHAN AUTH USERS - NEW RULE ==========
// Fix for: Client verifies email, app goes fresh, CEO sees (0), Login says "not registered"
// Called from CEO: FirebaseFunctions.instance.httpsCallable('recoverOrphanAuthUsers').call({})
// NEW RULE:
//  - If Auth emailVerified == true -> Create as APPROVED, canLogin true, status approved. Can login straight, NO CEO.
//  - If Auth emailVerified == false -> Create as PENDING, canLogin false, status pending. Still needs Gmail verify.
//  - Skip CEO + Skip Nurses (if UID already exists in nurses, do NOT create as client)
exports.recoverOrphanAuthUsers = onCall(
  { region: 'us-central1', timeoutSeconds: 540 },
  async (request) => {
    const db = admin.database();
    const fs = admin.firestore();
    let nextPageToken; let recovered = []; let alreadyOk = 0; let approvedNow = 0;
    do {
      const list = await admin.auth().listUsers(1000, nextPageToken);
      for (const u of list.users) {
        const email = String(u.email || '').toLowerCase();
        if (!email) continue;
        if (email === 'joshouapee@gmail.com' || email === 'lovecareglobal@gmail.com') continue;
        // Skip if already has nurse record - never convert nurse to client
        const nurseSnap = await db.ref('nurses/' + u.uid).get();
        if (nurseSnap.exists()) { alreadyOk++; continue; }
        const snap = await db.ref('clients/' + u.uid).get();
        const snap2 = await db.ref('ceoRegistrationCenter/clients/' + u.uid).get();
        if (snap.exists() || snap2.exists()) {
          // Already exists but maybe still Pending while Auth says verified -> auto-approve it now (new rule fix)
          if (u.emailVerified) {
            const fix = { emailVerified: true, verifiedByEmail: true, isApproved: true, approved: true, status: 'approved', approvalStatus: 'approved', canLogin: true, isComplete: true, hasAll4: true, updatedAt: Date.now() };
            await db.ref('clients/' + u.uid).update(fix).catch(()=>{});
            await db.ref('ceoRegistrationCenter/clients/' + u.uid).update(fix).catch(()=>{});
            await db.ref('client_registrations/' + u.uid).update(fix).catch(()=>{});
            await fs.collection('clients').doc(u.uid).set(fix, { merge: true }).catch(()=>{});
            approvedNow++;
          }
          alreadyOk++;
          continue;
        }
        const verified = !!u.emailVerified;
        const name = u.displayName || '';
        const profile = {
          uid: u.uid, id: u.uid, email: email, fullName: name, name: name, username: '', phone: u.phoneNumber || '',
          role: 'client', type: 'client',
          emailVerified: verified, verifiedByEmail: verified,
          // NEW RULE: Verified = Approved, Not verified = Pending
          isApproved: verified, approved: verified,
          status: verified ? 'approved' : 'pending',
          approvalStatus: verified ? 'approved' : 'pending',
          canLogin: verified, isVerified: verified,
          isComplete: verified, hasAll4: verified,
          needsProfile: name === '',
          createdAt: Date.now(), recoveredAt: Date.now(), recoveredBy: 'CEO Recover',
        };
        await db.ref('clients/' + u.uid).set(profile);
        await db.ref('ceoRegistrationCenter/clients/' + u.uid).set(profile);
        await db.ref('client_registrations/' + u.uid).set(profile);
        await fs.collection('clients').doc(u.uid).set({ ...profile, createdAt: admin.firestore.FieldValue.serverTimestamp() }, { merge: true }).catch(()=>{});
        if (verified) {
          const emailKey = sanitizeEmailKey(email);
          await db.ref('allowedClients/' + emailKey).set(profile).catch(()=>{});
          await db.ref('allowedClientsByUid/' + u.uid).set(profile).catch(()=>{});
        }
        recovered.push(email + (verified ? ' [VERIFIED->APPROVED]' : ' [PENDING]'));
      }
      nextPageToken = list.pageToken;
    } while (nextPageToken);
    return { ok: true, recovered: recovered.length, alreadyOk, approvedNow, emails: recovered, message: 'Recovered ' + recovered.length + ' missing clients, auto-approved ' + approvedNow + ' verified ones' };
  }
);

// ========== FIX ALL CLIENTS TO NEW RULE ==========
// One-time: Scan all existing RTDB clients, if their Auth says verified, approve them.
// Called from CEO if you want: httpsCallable('fixAllClientsToNewRule').call({})
// Use this for Michael + all old clients wey still show Pending even though dem don verify.
exports.fixAllClientsToNewRule = onCall(
  { region: 'us-central1', timeoutSeconds: 540 },
  async (request) => {
    const db = admin.database();
    const fs = admin.firestore();
    let fixed = 0; let stillPending = 0; let emails = [];
    const snap = await db.ref('clients').get();
    if (!snap.exists()) return { ok: true, fixed: 0, message: 'No clients in RTDB' };
    const val = snap.val();
    for (const uid of Object.keys(val)) {
      try {
        const u = await admin.auth().getUser(uid);
        if (u.emailVerified) {
          const fix = { emailVerified: true, verifiedByEmail: true, isApproved: true, approved: true, status: 'approved', approvalStatus: 'approved', canLogin: true, isComplete: true, hasAll4: true, updatedAt: Date.now() };
          await db.ref('clients/' + uid).update(fix);
          await db.ref('ceoRegistrationCenter/clients/' + uid).update(fix).catch(()=>{});
          await db.ref('client_registrations/' + uid).update(fix).catch(()=>{});
          await fs.collection('clients').doc(uid).set(fix, { merge: true }).catch(()=>{});
          fixed++;
          emails.push(u.email);
        } else {
          stillPending++;
        }
      } catch (_) { stillPending++; }
    }
    return { ok: true, fixed, stillPending, emails, message: 'Auto-approved ' + fixed + ' verified clients, ' + stillPending + ' still pending (not verified)' };
  }
);

// ========== OTP - Option B Custom OTP (NO reCAPTCHA) ==========
// WHY OTP NEVER ARRIVED BEFORE: there was NO sendOtp / verifyOtp in this file.
// The app screen said "SMS OTP sent" but no function existed to call Arkesel / Twilio.
// Now the app calls:
//   FirebaseFunctions.instance.httpsCallable('sendOtp').call({'phone': '+233...', 'appHash': 'abcDEF12345'})
//   FirebaseFunctions.instance.httpsCallable('verifyOtp').call({'phone': '+233...', 'code': '123456'})
// Aliases sendSmsOtp / verifySmsOtp do the same, in case the app uses those names.
// Storage: RTDB phoneOtps/{digitsOnly} = { code, expiresAt, attempts, lastSentAt }
//   - Code is 6 digits, valid 5 minutes, max 5 verify attempts, resend allowed after 30 seconds.
//   - Code is NEVER returned to the client. Verify only returns ok:true / ok:false.
// SMS text:
//   - If app sends appHash (Android SMS Retriever), text is "<#> Love Care Global: Your code is 123456. <hash>"
//     so Android auto-reads it. If no hash, plain text is sent and user types the code.
//   - +233 -> Arkesel sender Lovecare. Everything else -> Twilio number.
function otpKey(phone) { return normPhone(phone).replace(/\D/g, ''); }
async function sendOtpCore(request) {
  const data = request.data || {};
  const phone = normPhone(data.phone || data.phoneNumber || data.to || '');
  if (!phone) throw new HttpsError('invalid-argument', 'phone is required, e.g. +233...');
  const appHash = String(data.appHash || data.appSignature || '').trim();
  const db = admin.database();
  const key = otpKey(phone);
  const ref = db.ref('phoneOtps/' + key);
  const now = Date.now();
  const snap = await ref.get().catch(() => null);
  const prev = snap && snap.exists() ? (snap.val() || {}) : {};
  if (prev.lastSentAt && now - Number(prev.lastSentAt || 0) < 30 * 1000) {
    const wait = Math.ceil((30 * 1000 - (now - Number(prev.lastSentAt || 0))) / 1000);
    return { ok: false, reason: 'wait', retryIn: wait, message: 'Wait ' + wait + 's before resending' };
  }
  // ---- GHANA (+233): Use Arkesel MANAGED OTP - Arkesel makes + sends + stores the code ----
  // POST /api/otp/generate { phone_number: digits only NO +, sender_id, message with %otp_code% }
  // Success = { code: "1000" }. This is more reliable than our own code + plain SMS.
  if (phone.startsWith('+233')) {
    const S = getSmsSecrets();
    if (!S.arkeselKey) return { ok: false, reason: 'sms_failed', message: 'ARKESEL_API_KEY secret not set.' };
    const digits = phone.replace(/\D/g, '');
    try {
      const res = await fetch('https://sms.arkesel.com/api/otp/generate', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'api-key': S.arkeselKey },
        body: JSON.stringify({
          // FIX 2026-12-11: Arkesel live API validates `number` field, not `phone_number` alone.
          // Error was: "The number field is required."
          // Docs contradict each other (one says `number` with +, one says `phone_number` without +).
          // Send BOTH so either validator passes: number = +233..., phone_number = 233... digits.
          number: phone,
          phone_number: digits,
          sender_id: S.arkeselSender,
          message: 'Love Care Global: Your code is %otp_code%. Do not share. Valid for 5 minutes.',
          expiry: 5, length: 6, medium: 'sms', type: 'numeric',
        }),
      });
      const j = await res.json().catch(() => ({}));
      console.log('Arkesel OTP generate to', digits, 'http', res.status, JSON.stringify(j).slice(0, 400));
      // FIX 2026-12-11: Only save lastSentAt on SUCCESS.
      // Before, even a failed Arkesel call saved lastSentAt, so the next tap
      // returned 'wait' in 1 second and blocked retry for 30s even though no SMS was sent.
      if (String(j.code || '') === '1000') {
        await ref.set({ phone, lastSentAt: now, createdAt: now, via: 'arkesel_otp' }).catch(()=>{});
        return { ok: true, phone, expiresIn: 300, message: 'OTP sent' };
      }
      if (['1007','1008'].includes(String(j.code || ''))) return { ok: false, reason: 'sms_failed', message: 'Arkesel balance low. Top up, then Resend.' };
      return { ok: false, reason: 'sms_failed', message: 'Arkesel OTP failed: ' + (j.message || ('code ' + j.code)) + '. Tap Resend.' };
    } catch (e) {
      console.error('Arkesel OTP generate failed', e);
      return { ok: false, reason: 'sms_failed', message: 'Arkesel OTP failed. Check connection, then Resend.' };
    }
  }
  // ---- REST OF WORLD: keep our own code + Twilio SMS (same as before) ----
  const code = String(Math.floor(100000 + Math.random() * 900000));
  const expiresAt = now + 5 * 60 * 1000;
  await ref.set({ phone, code, expiresAt, attempts: 0, lastSentAt: now, createdAt: now });
  let text = 'Love Care Global: Your code is ' + code + '. Do not share. Valid for 5 minutes.';
  if (appHash) text = '<#> Love Care Global: Your code is ' + code + '. ' + appHash;
  const sent = await sendSmsWorldwide(phone, text);
  if (!sent) {
    console.log('sendOtp: SMS provider returned false for', phone, '- check Secret Manager secrets + wallet balance + Arkesel Reports');
    return { ok: false, reason: 'sms_failed', message: 'SMS provider failed. Check Arkesel balance / Reports and Secret Manager secrets, then Resend.' };
  }
  return { ok: true, phone, expiresIn: 300, message: 'OTP sent' };
}
async function verifyOtpCore(request) {
  const data = request.data || {};
  const phone = normPhone(data.phone || data.phoneNumber || data.to || '');
  const code = String(data.code || data.otp || '').trim();
  if (!phone || !code) throw new HttpsError('invalid-argument', 'phone and code are required');
  // ---- GHANA: Ask Arkesel if code is correct. Success = { code: "1100" } ----
  if (phone.startsWith('+233')) {
    const S = getSmsSecrets();
    if (!S.arkeselKey) return { ok: false, reason: 'sms_failed', message: 'ARKESEL_API_KEY secret not set.' };
    const digits = phone.replace(/\D/g, '');
    try {
      const res = await fetch('https://sms.arkesel.com/api/otp/verify', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'api-key': S.arkeselKey },
        body: JSON.stringify({ number: phone, phone_number: digits, code }),
      });
      const j = await res.json().catch(() => ({}));
      console.log('Arkesel OTP verify for', digits, 'http', res.status, JSON.stringify(j).slice(0, 300));
      if (String(j.code || '') === '1100') {
        await admin.database().ref('phoneOtps/' + otpKey(phone)).remove().catch(()=>{});
        return { ok: true, phone, message: 'Verified' };
      }
      return { ok: false, reason: 'wrong', message: 'Wrong or expired code. Try again or tap Resend.' };
    } catch (e) {
      console.error('Arkesel OTP verify failed', e);
      return { ok: false, reason: 'wrong', message: 'Verify failed. Try again.' };
    }
  }
  // ---- REST OF WORLD: check our own stored code ----
  const db = admin.database();
  const key = otpKey(phone);
  const ref = db.ref('phoneOtps/' + key);
  const snap = await ref.get().catch(() => null);
  if (!snap || !snap.exists()) return { ok: false, reason: 'not_found', message: 'No OTP found. Tap Resend.' };
  const v = snap.val() || {};
  if (Number(v.attempts || 0) >= 5) { await ref.remove().catch(()=>{}); return { ok: false, reason: 'too_many', message: 'Too many attempts. Tap Resend.' }; }
  if (Date.now() > Number(v.expiresAt || 0)) { await ref.remove().catch(()=>{}); return { ok: false, reason: 'expired', message: 'Code expired. Tap Resend.' }; }
  if (String(v.code || '') !== code) {
    await ref.update({ attempts: Number(v.attempts || 0) + 1 }).catch(()=>{});
    return { ok: false, reason: 'wrong', message: 'Wrong code. Try again.' };
  }
  await ref.remove().catch(()=>{});
  return { ok: true, phone, message: 'Verified' };
}
exports.sendOtp = onCall({ region: 'us-central1', secrets: ALL_SMS_SECRETS }, sendOtpCore);
exports.verifyOtp = onCall({ region: 'us-central1', secrets: ALL_SMS_SECRETS }, verifyOtpCore);
exports.sendSmsOtp = onCall({ region: 'us-central1', secrets: ALL_SMS_SECRETS }, sendOtpCore);
exports.verifySmsOtp = onCall({ region: 'us-central1', secrets: ALL_SMS_SECRETS }, verifyOtpCore);

// ---------- STEP ALERT (pushQueue) - FIXED ----------
// FIX: The old appended block re-defined ARKESEL_API_KEY / ARKESEL_SENDER_ID
// with defineString() (a .env PARAM), while this file already defines them
// at the top with defineSecret() (Secret Manager). Two definitions of the
// same name + a param with no value = GitHub Actions deploy fails with:
// "In non-interactive mode but have no value for ARKESEL_API_KEY, ARKESEL_SENDER_ID"
// This version defines NOTHING new. It reuses what is already in this file:
//   onValueCreated (imported at top), ALL_SMS_SECRETS (Secret Manager),
//   getSmsSecrets() / sendSmsWorldwide() (Arkesel for +233, Twilio otherwise),
//   sendBookingPush() style: topic user_<uid>, channel love_care_alerts,
//   sound love_care_bell - the channel the app actually creates.
// So: no .env file needed, no GitHub Secret -> .env step needed in Actions.
// The secrets only need to exist in Secret Manager (where your OTP ones are).
exports.onStepAlert = onValueCreated(
  { ref: 'pushQueue/{key}', region: 'us-central1', secrets: ALL_SMS_SECRETS },
  async (event) => {
    const q = event.data ? event.data.val() : null;
    if (!q) return null;
    // FIX 2026-12-13 (Problem 1): NEVER trust q.toUid / q.toPhone.
    // The app was writing the CLIENT's phone into pushQueue for every step,
    // so Arkesel sent "Client confirmed work done", "Cash confirmed" etc
    // to the client. Now the recipient is re-derived from bookings/<bookingId>
    // + the stage routing table (same as onBookingChanged). A queued entry
    // for the wrong person is corrected, not forwarded.
    // FIX 2026-12-13 v4 (nurse screenshot): q.toUid / q.toPhone are NEVER trusted.
    // The nurse's phone writes the pushQueue entry for Accepted/Arrived/Start Work
    // and puts HIS OWN phone in toPhone - old code forwarded it, so the nurse got
    // the client's messages back. Now: recipient comes ONLY from bookings/<bookingId>.
    // If the booking cannot be found, or the wanted side has no UID, ABORT the
    // whole entry - send nothing to nobody. A skipped message is fixable in logs;
    // a message to the wrong person is not.
    let toUid = '';
    let toPhone = '';
    let _resolved = false;
    const _stageTo = { pending: 'nurse', accepted: 'client', arrived: 'client', in_progress: 'client', work_done_by_nurse: 'client', completed: 'nurse' };
    const _wanted = _stageTo[q.status || ''] || '';
    if (_wanted && bookingId) {
      try {
        const _bs = await admin.database().ref('bookings/' + bookingId).get();
        if (_bs.exists()) {
          const _b = { ..._bs.val(), bookingId };
          toUid = _wanted === 'nurse' ? (_b.nurseId || _b.nurseUid || '') : (_b.clientId || _b.clientUid || _b.userId || '');
          if (toUid) {
            toPhone = await phoneFor(_b, _wanted); // '' if that side has no phone - SMS skipped, never sent to other side
            _resolved = true;
          }
        }
      } catch (_) {}
    }
    if (!_resolved) {
      try { await event.data.ref.update({ status: 'skipped_no_booking_recipient', sentAt: Date.now(), wanted: _wanted || '', bookingId: bookingId || '' }); } catch (_) {}
      console.log('StepAlert ABORTED: no booking recipient for', q.status, 'booking', bookingId, '- q.toUid/q.toPhone ignored on purpose');
      return null;
    }
    const bookingId = q.bookingId || '';
    const status = q.status || '';
    // Whitelist: only the 7 steps ring. pushQueue entries for on_the_way,
    // client_confirmed_finished, cancel, rejected etc are dropped silently.
    // (App side already filters too - this is the server backstop.)
    // NEW RULE 2026-12-13: cash_confirmed REMOVED - Cash alone must NOT notify the nurse.
    // Cash+Rated together is sent by onBookingChanged (completed + rated + cash).
    if (!['pending','accepted','arrived','in_progress','work_done_by_nurse','completed'].includes(status)) {
      try { await event.data.ref.update({ status: 'skipped_not_a_sound_step', sentAt: Date.now() }); } catch (_) {}
      return null;
    }
    if (status === 'completed' && q.rated === false) {
      try { await event.data.ref.update({ status: 'skipped_not_rated_yet', sentAt: Date.now() }); } catch (_) {}
      return null;
    }
    const title = q.title || 'Love Care Global';
    const body = q.body || '';
    // FCM: same as onBookingChanged - topic user_<uid>, NOT a token lookup.
    // The app subscribes to topic user_<uid> in PushService.init(uid).
    if (toUid) {
      try {
        await admin.messaging().send({
          topic: 'user_' + toUid,
          notification: { title: title, body: body },
          data: { type: 'booking', bookingId: String(bookingId), status: String(status), url: '/love-care-global/#/client-dashboard' },
          android: { priority: 'high', notification: { channelId: 'love_care_alerts', sound: 'love_care_bell', tag: String(bookingId) } },
          apns: { payload: { aps: { sound: 'love_care_bell.wav', 'content-available': 1 } } },
          webpush: { notification: { title: title, body: body, icon: '/icons/Icon-192.png' } },
        });
      } catch (e) { console.log('StepAlert FCM failed', e.message); }
    }
    // SMS: reuse sendSmsWorldwide - it already picks Arkesel for +233.
    // If phoneFor() returned '' (no phone for the right side), skip SMS entirely.
    // Never fall back to q.toPhone here - that was the bug.
    // from the Secret Manager secrets, and Twilio for the rest of the world.
    // No defineString / defineSecret here, so deploy never asks for a value.
    if (toPhone && _wanted) {
      try { await sendSmsWorldwide(toPhone, ((body && body.startsWith(title)) ? body : (title + ' - ' + body)) + ' (Booking ' + bookingId + ')'); } catch (e) { console.log('StepAlert Arkesel failed', e.message); }
    } else if (!toPhone) { console.log('StepAlert SMS skipped: no phone for', _wanted, 'booking', bookingId); }
    try { await event.data.ref.update({ status: 'sent', sentAt: Date.now() }); } catch (_) {}
    return null;
  }
);
