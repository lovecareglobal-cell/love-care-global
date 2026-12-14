// ===== LOVE CARE GLOBAL - functions/index.js =====
// FCM ONLY. No Arkesel, No Twilio, No Voice Call, No SMS.
// In-app = SILENT. Closed-app / Phone sleep = WAKE-UP + love_care_bell
// HOW IT WORKS:
// - Booking created (pending) -> WAKE-UP -> NURSE
// - cash&rated -> WAKE-UP -> NURSE
// - accepted / arrived / start work / work done -> WAKE-UP -> CLIENT
// - DATA-ONLY = NO notification:{title,body} for Android.
//   If you send notification message, Android plays default ding
//   and will NOT play love_care_bell.

const { onValueWritten } = require('firebase-functions/v2/database');
const admin = require('firebase-admin');

if (admin.apps.length === 0) {
  admin.initializeApp();
}

// 👇 V3 = NEW channel, forces Android to create fresh channel with bell sound
const CHANNEL_ID = 'love_care_alerts_v3';

function _normStatus(s) {
  return String(s || '').toLowerCase().replace(/[\s\-_]/g, '');
}

async function _getFcmToken(uid, booking, tokenFields) {
  for (const f of tokenFields) {
    if (booking[f] && String(booking[f]).length > 20) return String(booking[f]);
  }
  for (const objKey of ['nurse', 'client']) {
    const o = booking[objKey];
    if (o && typeof o === 'object' && o.fcmToken && String(o.fcmToken).length > 20) return String(o.fcmToken);
  }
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

async function _sendDataOnlyFcm(token, title, body, type, tag) {
  if (!token) { console.log('FCM BLOCKED', tag, 'no FCM token'); return false; }
  try {
    const res = await admin.messaging().send({
      token: token,
      data: { title: title, body: body, type: type },
      android: { priority: 'high', notification: { channelId: CHANNEL_ID } },
      apns: { payload: { aps: { sound: 'default' } } },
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

  if (!isNew && status === beforeStatus) return;

  // 1. NEW BOOKING (pending) -> WAKE-UP NURSE
  if (isNew && (status === 'pending' || status === '')) {
    const nurseId = after.nurseId || after.nurseUid || after.assignedNurseId || after.nurse_id || '';
    const token = await _getFcmToken(nurseId, after, ['nurseFcmToken', 'nurseToken', 'fcmToken']);
    const ok = await _sendDataOnlyFcm(token, 'New Booking Offer', 'A client booked you. Open app to accept.', 'new_booking', 'FCM-1-NEW-OFFER-NURSE');
    console.log('FCM-1', bookingId, 'nurseId', nurseId, 'sent', ok);
    return;
  }

  // 2. CASH & RATED -> WAKE-UP NURSE
  if (status === 'cashandrated' || status === 'cashrated') {
    if (beforeStatus === status) return;
    const nurseId = after.nurseId || after.nurseUid || after.assignedNurseId || '';
    const token = await _getFcmToken(nurseId, after, ['nurseFcmToken', 'nurseToken', 'fcmToken']);
    await _sendDataOnlyFcm(token, 'New Booking Offer', 'A client booked you - cash and rated. Open app to accept.', 'new_booking', 'FCM-CASH-RATED-NURSE');
    return;
  }

  // 3. ACCEPTED / ARRIVED / START WORK / WORK DONE -> WAKE-UP CLIENT
  const toClient = ['accepted', 'arrived', 'startwork', 'workdone', 'workcompleted', 'completed'];
  if (toClient.includes(status) && beforeStatus !== status) {
    const clientId = after.clientId || after.clientUid || after.userId || after.ownerId || after.client_id || '';
    const token = await _getFcmToken(clientId, after, ['clientFcmToken', 'clientToken', 'fcmToken']);
    let body = '';
    if (status === 'accepted') body = 'Your nurse accepted your booking.';
    if (status === 'arrived') body = 'Your Love Care Global nurse has arrived.';
    if (status === 'startwork') body = 'Your nurse has started work.';
    if (status === 'workdone' || status === 'workcompleted' || status === 'completed') body = 'Work done. Please rate your nurse.';
    await _sendDataOnlyFcm(token, 'Love Care Global', body, status, 'FCM-CLIENT-' + status.toUpperCase());
    return;
  }

  console.log('FCM SKIP', bookingId, 'status', status, 'before', beforeStatus);
});
