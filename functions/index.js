// ===== APPEND THIS TO THE END OF YOUR DEPLOYED functions/index.js =====
// DO NOT replace the whole index.js with this - append it, then deploy.
// VOICE ONLY: Call 1 = new offer -> NURSE. Call 2 = arrived -> CLIENT. SMS stays OFF.
//
// WHY THE LAST TEST HAD NO CALL:
// 1. The voice files before were SNIPPETS, never a complete deployed trigger.
//    Your deployed index_wakeup.js has ZERO voice code, so Firebase never called Arkesel.
// 2. Battery unrestricted + Notifications allowed do NOT matter here.
//    This is a real phone call placed by Arkesel server, not a push.
// 3. Voice is billed from Arkesel MAIN BALANCE, not SMS credits. Main Balance must be > 0.
//
// BEFORE DEPLOY: Arkesel dashboard -> Voice API docs: copy EXACT Voice URL + field names
// and paste over VOICE_URL below if yours differs. Check Main Balance > 0.
// AFTER DEPLOY: test with a FRESH booking (old BK_179... will not re-call).
// Then Firebase Console -> Functions -> Logs, search VOICE.

const VOICE_URL = 'https://sms.arkesel.com/api/v2/voice/send'; // REPLACE with exact URL from YOUR Arkesel Voice API docs if different
const VOICE_SENDER_ID = 'Lovecare';

function _voiceNormPhone(p) {
  let s = String(p || '').replace(/[^0-9+]/g, '');
  if (!s) return '';
  if (s.startsWith('+')) return s;
  if (s.startsWith('233')) return '+' + s;
  if (s.startsWith('0')) return '+233' + s.slice(1);
  if (s.length === 9) return '+233' + s;
  return '+' + s;
}

async function _sendArkeselVoiceCall(toPhone, message, tag) {
  const to = _voiceNormPhone(toPhone);
  if (!to) { console.log('VOICE BLOCKED', tag, 'no phone'); return false; }
  const apiKey = process.env.ARKESEL_API_KEY || '';
  if (!apiKey) { console.log('VOICE BLOCKED', tag, 'no ARKESEL_API_KEY secret'); return false; }
  try {
    const res = await fetch(VOICE_URL, { method: 'POST', headers: { 'Content-Type': 'application/json', 'api-key': apiKey }, body: JSON.stringify({ sender: VOICE_SENDER_ID, message: message, recipients: [to] }) });
    const text = await res.text().catch(() => '');
    console.log('VOICE SENT', tag, '->', to, 'http', res.status, text.slice(0, 400));
    try { const j = JSON.parse(text); if (String(j.code) === '1100') return true; console.log('VOICE FAILED', tag, 'Arkesel code', j.code, j.message || ''); return false; } catch (_) { return res.status >= 200 && res.status < 300; }
  } catch (e) { console.log('VOICE FAILED', tag, '->', to, e.message); return false; }
}

const { onValueWritten } = require('firebase-functions/v2/database');
exports.voiceCallsForBookings = onValueWritten({ ref: 'bookings/{bookingId}', secrets: ['ARKESEL_API_KEY'] }, async (event) => {
  const bookingId = event.params.bookingId;
  const after = event.data.after.val() || {}; const before = event.data.before.val() || {};
  const status = String(after.status || after.bookingStatus || '').toLowerCase().replace(/[\s\-_]/g, '');
  const beforeStatus = String(before.status || before.bookingStatus || '').toLowerCase().replace(/[\s\-_]/g, '');
  const isNew = !event.data.before.exists();
  if (isNew && (status === 'pending' || status === '')) {
    if (after.voicePendingSent === true) return;
    const nursePhone = after.nursePhone || after.smsToNursePhone || after.smsPendingTo || '';
    const clientPhone = after.clientPhone || after.client_phone || '';
    if (!nursePhone) { console.log('VOICE 1 BLOCKED', bookingId, 'no nurse phone in booking - NOT calling client'); return; }
    if (_voiceNormPhone(nursePhone) === _voiceNormPhone(clientPhone) && clientPhone) { console.log('VOICE 1 BLOCKED', bookingId, 'nurse phone == client phone'); return; }
    const ok = await _sendArkeselVoiceCall(nursePhone, 'You have gotten a new offer from Love Care Global. Kindly open the app to accept or reject.', 'VOICE-1-NEW-OFFER');
    if (ok) { try { await admin.database().ref('bookings/' + bookingId + '/voicePendingSent').set(true); } catch (_) {} }
    return;
  }
  if (status === 'arrived' && beforeStatus !== 'arrived') {
    if (after.voiceArrivedSent === true) return;
    const clientPhone = after.clientPhone || after.client_phone || ''; const nursePhone = after.nursePhone || '';
    if (!clientPhone) { console.log('VOICE 2 BLOCKED', bookingId, 'no client phone in booking - NOT calling nurse'); return; }
    if (_voiceNormPhone(clientPhone) === _voiceNormPhone(nursePhone) && nursePhone) { console.log('VOICE 2 BLOCKED', bookingId, 'client phone == nurse phone'); return; }
    const ok = await _sendArkeselVoiceCall(clientPhone, 'Your Love Care Global nurse has arrived.', 'VOICE-2-NURSE-ARRIVED');
    if (ok) { try { await admin.database().ref('bookings/' + bookingId + '/voiceArrivedSent').set(true); } catch (_) {} }
    return;
  }
  // Every other status: NOTHING. No SMS, no call.
});
