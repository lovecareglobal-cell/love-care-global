// functions/index.js - deploy once: cd functions && npm install && firebase deploy --only functions
// This is the ONLY part that can ring a CLOSED app. The app itself cannot wake up
// on its own - Firebase must send an FCM push to the other side's phone.
//
// Watches every booking write and pushes to the OTHER side:
//   client books / confirms (lastChangedBy == 'client') -> push to NURSE
//   nurse accepts / moves a stage (lastChangedBy == 'nurse') -> push to CLIENT
// The push carries step + bookingId so the phone plays the right Love Care sound.
const { onValueWritten } = require('firebase-functions/v2/database');
const admin = require('firebase-admin');
admin.initializeApp();
const STEP = { pending: 0, accepted: 1, on_the_way: 2, arrived: 2, in_progress: 3, work_done_by_nurse: 3, client_confirmed_finished: 4, cash_confirmed: 5, cash_received_by_nurse: 5, completed: 5 };

async function tokenFor(path) {
  try { const s = await admin.database().ref(path).get(); return s.exists() ? (s.val().fcmToken || null) : null; } catch (_) { return null; }
}
async function send(token, data) {
  if (!token) return;
  try {
    await admin.messaging().send({
      token,
      notification: { title: 'Love Care Global', body: data.body },
      data: { bookingId: String(data.bookingId || ''), step: String(data.step || 0), to: data.to || '', status: data.status || '' },
      android: { priority: 'high', notification: { channelId: 'love_care_booking', sound: 'default' } },
      apns: { payload: { aps: { sound: 'default', 'content-available': 1 } } },
    });
  } catch (e) { console.log('FCM failed', e.message); }
}
exports.onBookingChanged = onValueWritten('bookings/{bookingId}', async (event) => {
  const after = event.data.after.val();
  if (!after) return;
  const status = String(after.status || 'pending').toLowerCase();
  const by = String(after.lastChangedBy || 'client').toLowerCase();
  const nurseId = String(after.nurseId || after.nurseUid || '');
  const clientId = String(after.clientId || after.clientUid || after.userId || '');
  const clientEmailKey = String(after.clientEmail || '').toLowerCase().replace(/[^a-z0-9]/g, '_');
  const step = STEP[status] ?? 0;
  const bookingId = event.params.bookingId;
  if (by === 'client') {
    // Client acted -> ring the NURSE (new offer / confirm / cancel / cash)
    const token = await tokenFor(`nurses/${nurseId}`);
    await send(token, { bookingId, step, to: 'nurse', status, body: status === 'pending' ? 'New booking offer - tap to open' : `Client: ${status.replaceAll('_', ' ')} - tap to open` });
  } else if (by === 'nurse') {
    // Nurse acted -> ring the CLIENT (Accept / On The Way / Arrived / Work Done)
    let token = clientId ? await tokenFor(`users/${clientId}`) : null;
    if (!token && clientEmailKey) token = await tokenFor(`users/${clientEmailKey}`);
    if (!token && clientId) token = await tokenFor(`nurses/${clientId}`);
    await send(token, { bookingId, step, to: 'client', status, body: status === 'accepted' ? 'Nurse accepted your booking - tap to open' : `Nurse: ${status.replaceAll('_', ' ')} - tap to open` });
  }
});
