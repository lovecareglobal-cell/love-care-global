// ===== LOVE CARE GLOBAL - functions/index.js - PATCHED =====
// PATCH: ttl:0 + data{bookingId,channelId,sound} + removed useless android.notification.channelId.
// Still DATA-ONLY. Still FCM ONLY. No Arkesel / Twilio / SMS / Voice Call.
// FCM ONLY. No Arkesel, No Twilio, No Voice Call, No SMS.
// Voice ONLY when app is closed = Android notification sound
// (love_care_bell.mp3) played by main.dart background handler.
//
// HOW IT WORKS:
// - Booking created (pending) -> FCM DATA-ONLY -> NURSE
// - cash&rated -> FCM DATA-ONLY -> NURSE (to accept)
// - accepted / arrived / start work / work done -> FCM DATA-ONLY -> CLIENT
// - Every other write: NOTHING.
// - DATA-ONLY means: NO notification:{title,body} for Android.
//   If you send notification message, Android plays default ding
//   and will NOT play love_care_bell.
//
// DEPLOY:
//   firebase deploy --only functions
// TEST:
//   Fresh booking only. Old bookings will NOT re-notify.
//   Firebase Console -> Functions -> Logs, search FCM.
//
// IF YOUR OLD index.js HAS OTHER FUNCTIONS (CEO, chat, etc):
// DO NOT replace whole file with this one - copy only the
// bookings FCM trigger below and append it to your old file.

const { onValueWritten } = require('firebase-functions/v2/database');
const admin = require('firebase-admin');

if (admin.apps.length === 0) {
  admin.initializeApp();
}

const CHANNEL_ID = 'love_care_alerts_v2';

function _normStatus(s) {
  return String(s || '').toLowerCase().replace(/[\s\-_]/g, '');
}

function _normPhone(p) {
  let s = String(p || '').replace(/[^0-9+]/g, '');
  if (!s) return '';
  if (s.startsWith('+')) return s;
  if (s.startsWith('233')) return '+' + s;
  if (s.startsWith('0')) return '+233' + s.slice(1);
  if (s.length === 9) return '+233' + s;
  return '+' + s;
}

// Look for FCM token: 1) inside booking, 2) user nodes by uid
async function _getFcmToken(uid, booking, tokenFields) {
  // 1) Direct token fields in booking
  for (const f of tokenFields) {
    if (booking[f] && String(booking[f]).length > 20) return String(booking[f]);
  }
  // 2) Nested objects
  for (const objKey of ['nurse', 'client']) {
    const o = booking[objKey];
    if (o && typeof o === 'object' && o.fcmToken && String(o.fcmToken).length > 20) return String(o.fcmToken);
  }
  // 3) Lookup by uid
  if (!uid) return '';
  const paths = [
    'users/' + uid + '/fcmToken',
    'nurses/' + uid + '/fcmToken',
    'onlineNurses/' + uid + '/fcmToken',
    'nurse_registrations/' + uid + '/fcmToken',
    'clients/' + uid + '/fcmToken',
    'ceoRegistrationCenter/nurses/' + uid + '/fcmToken',
    'ceoRegistrationCenter/clients/' + uid + '/fcmToken',
  ];
  for (const path of paths) {
    try {
      const snap = await admin.database().ref(path).get();
      if (snap.exists() && String(snap.val()).length > 20) return String(snap.val());
    } catch (_) {}
  }
  return '';
}

// PATCHED:
// FIX 1: android.notification.channelId REMOVED - it does NOTHING for DATA-ONLY messages.
//   Android ignores it because there is no notification:{} object. Channel/sound must be
//   created by main.dart background handler from data.channelId / data.sound below.
// FIX 2: ttl: 0 - deliver NOW. Without it Android/Doze delays data messages until app opens.
//   That was why sound was only heard when app was opened.
// FIX 3: data now carries bookingId + channelId + sound so main.dart knows what to play/show.
async function _sendDataOnlyFcm(token, title, body, type, tag, bookingId) {
  if (!token) { console.log('FCM BLOCKED', tag, 'no FCM token'); return false; }
  try {
    const res = await admin.messaging().send({
      token: token,
      // DATA-ONLY - NO notification:{title,body} on purpose, so Android does NOT play default ding.
      data: {
        title: title,
        body: body,
        type: type,
        bookingId: String(bookingId || ''),
        channelId: CHANNEL_ID,
        sound: 'love_care_bell', // file name WITHOUT .mp3 - must match main.dart
        click_action: 'FLUTTER_NOTIFICATION_CLICK',
      },
      android: {
        priority: 'high',
        ttl: 0, // deliver NOW, do not queue until app opens
        // NOTE: no android.notification here - background handler creates it
      },
      apns: {
        headers: { 'apns-priority': '10', 'apns-push-type': 'background' },
        payload: { aps: { 'content-available': 1, sound: 'default' } },
      },
    });
    console.log('FCM SENT', tag, '->', token.slice(0, 20) + '...', res);
    return true;
  } catch (e) {
    console.log('FCM FAILED', tag, e.message);
    return false;
  }
}

exports.fcmForBookings = onValueWritten({ ref: 'bookings/{bookingId}' }, async (event) => {
  const bookingId = event.params.bookingId;
  const after = event.data.after.val() || {};
  const before = event.data.before.val() || {};
  const isNew = !event.data.before.exists();

  const status = _normStatus(after.status || after.bookingStatus);
  const beforeStatus = _normStatus(before.status || before.bookingStatus);

  // Ignore writes that did not change status (e.g. flag writes, chat, etc)
  // except for brand-new bookings.
  if (!isNew && status === beforeStatus) return;

  // ---------- 1. NEW BOOKING (pending) -> NURSE ----------
  if (isNew && (status === 'pending' || status === '')) {
    const nurseId = after.nurseId || after.nurseUid || after.assignedNurseId || after.nurse_id || '';
    const token = await _getFcmToken(nurseId, after, ['nurseFcmToken', 'nurseToken', 'fcmToken']);
    const ok = await _sendDataOnlyFcm(
      token,
      'New Booking Offer',
      'A client booked you. Open app to accept.',
      'new_booking',
      'FCM-1-NEW-OFFER-NURSE', bookingId
    );
    console.log('FCM-1', bookingId, 'nurseId', nurseId, 'sent', ok);
    return;
  }

  // ---------- 2. CASH & RATED -> NURSE (to accept) ----------
  if (status === 'cashandrated' || status === 'cashrated') {
    if (beforeStatus === status) return;
    const nurseId = after.nurseId || after.nurseUid || after.assignedNurseId || '';
    const token = await _getFcmToken(nurseId, after, ['nurseFcmToken', 'nurseToken', 'fcmToken']);
    await _sendDataOnlyFcm(token, 'New Booking Offer', 'A client booked you - cash and rated. Open app to accept.', 'new_booking', 'FCM-CASH-RATED-NURSE', bookingId);
    return;
  }

  // ---------- 3. ACCEPTED / ARRIVED / START WORK / WORK DONE -> CLIENT ----------
  const toClient = ['accepted', 'arrived', 'startwork', 'workdone', 'workcompleted', 'completed'];
  if (toClient.includes(status) && beforeStatus !== status) {
    const clientId = after.clientId || after.clientUid || after.userId || after.ownerId || after.client_id || '';
    const token = await _getFcmToken(clientId, after, ['clientFcmToken', 'clientToken', 'fcmToken']);
    let body = '';
    if (status === 'accepted') body = 'Your nurse accepted your booking.';
    if (status === 'arrived') body = 'Your Love Care Global nurse has arrived.';
    if (status === 'startwork') body = 'Your nurse has started work.';
    if (status === 'workdone' || status === 'workcompleted' || status === 'completed') body = 'Work done. Please rate your nurse.';
    await _sendDataOnlyFcm(token, 'Love Care Global', body, status, 'FCM-CLIENT-' + status.toUpperCase(), bookingId);
    return;
  }

  // Every other status: NOTHING. No SMS, no call, no FCM.
  console.log('FCM SKIP', bookingId, 'status', status, 'before', beforeStatus);
});
