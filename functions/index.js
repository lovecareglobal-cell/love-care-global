// functions/index.js - ARKESEL: VOICE ONLY, SMS OFF FOR EVERYTHING
// RULE (from user, final):
//   ALLOWED:  2 voice calls ONLY
//     Call 1: New offer  -> NURSE  : "You have gotten a new offer, kindly accept or reject."
//     Call 2: Nurse arrived -> CLIENT: "Your nurse has arrived."
//   BLOCKED:  ALL SMS. Pending, accepted, arrived, start work, work done,
//             client OK, cash, rating, cancel - NONE of them sends an SMS.
//             The old "Love Care: New booking BK_... Open app to accept" SMS
//             is GONE. It was the SMS that went to the wrong person before.
//   WHY: SMS costs money + goes to the wrong person when numbers are stale.
//        Voice calls go to the right person (guarded) and get attention.
//
// HOW TO USE: Replace your whole functions/index.js SMS section with this
// file, keep your existing FCM push section if you want in-app banners.
// Then:  firebase deploy --only functions
// To prove SMS is off, check Firebase logs after a test booking:
//   you must see "SMS BLOCKED" lines and ZERO Arkesel SMS charges.

const functions = require('firebase-functions');
const admin = require('firebase-admin');
try { admin.initializeApp(); } catch (_) {}
const db = admin.database();

// ===== MASTER SWITCH - SMS IS OFF, DO NOT TURN IT BACK ON =====
const SMS_ENABLED = false;

// This function replaces EVERY old sendSmsWorldwide() call in the file.
// Old code called sendSmsWorldwide(phone, text) from 6+ places - that is
// why SMS kept leaking out. Now every one of those calls lands HERE and
// is blocked. If you ever want SMS back for one step, do NOT flip this
// switch - add a separate, guarded function for that ONE step.
async function sendSmsWorldwide(toPhone, text) {
  if (!SMS_ENABLED) {
    console.log('SMS BLOCKED (SMS_ENABLED=false) - NOT sending to', String(toPhone || '').slice(0, 6) + '***', '| text:', String(text || '').slice(0, 60));
    return false;
  }
  // Unreachable while SMS_ENABLED is false. Kept so old call sites do not crash.
  return false;
}

// ---------- Arkesel Voice (the ONLY Arkesel call allowed) ----------
async function sendArkeselVoiceCall(toPhone, message, tag) {
  const to = String(toPhone || '').trim();
  if (!to) { console.log('VOICE BLOCKED', tag, 'no phone'); return false; }
  const apiKey = process.env.ARKESEL_API_KEY || (functions.config().arkesel || {}).api_key || '';
  if (!apiKey) { console.log('VOICE BLOCKED', tag, 'no ARKESEL_API_KEY secret'); return false; }
  try {
    const res = await fetch('https://api.arkesel.com/api/v2/voice/call', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ api_key: apiKey, to: to, message: message, sender_id: process.env.ARKESEL_SENDER_ID || 'Lovecare' }),
    });
    const text = await res.text();
    console.log('VOICE SENT', tag, '->', to, 'status', res.status, text.slice(0, 200));
    return res.ok;
  } catch (e) { console.log('VOICE FAILED', tag, '->', to, e.message); return false; }
}
function _clean(v) { return String(v || '').trim(); }

// ---------- CALL 1: NEW OFFER -> NURSE ONLY (voice, NOT SMS) ----------
async function voiceNewOffer(bookingId, b) {
  if (b.voicePendingSent === true) return;
  const nursePhone = _clean(b.smsToNursePhone || b.smsPendingTo || b.nursePhone);
  const clientPhone = _clean(b.clientPhone || b.clientAuthPhone);
  if (!nursePhone) { console.log('VOICE 1 BLOCKED', bookingId, 'no nurse phone - NOT calling client'); return; }
  if (nursePhone === clientPhone) { console.log('VOICE 1 BLOCKED', bookingId, 'nurse == client - NOT calling'); return; }
  const ok = await sendArkeselVoiceCall(nursePhone,
    'Hello, Love Care. You have gotten a new offer, kindly accept or reject. Open your Love Care app now to accept or reject.',
    'VOICE-1-NEW-OFFER');
  if (ok) { try { await db.ref(`bookings/${bookingId}/voicePendingSent`).set(true); } catch (_) {} }
}

// ---------- CALL 2: NURSE ARRIVED -> CLIENT ONLY (voice, NOT SMS) ----------
async function voiceNurseArrived(bookingId, b) {
  if (b.voiceArrivedSent === true) return;
  const clientPhone = _clean(b.clientPhone || b.clientAuthPhone);
  const nursePhone = _clean(b.smsToNursePhone || b.nursePhone);
  if (!clientPhone) { console.log('VOICE 2 BLOCKED', bookingId, 'no client phone - NOT calling nurse'); return; }
  if (clientPhone === nursePhone) { console.log('VOICE 2 BLOCKED', bookingId, 'client == nurse - NOT calling'); return; }
  const ok = await sendArkeselVoiceCall(clientPhone,
    'Hello, Love Care. Your nurse has arrived. Please open your door for your nurse.',
    'VOICE-2-NURSE-ARRIVED');
  if (ok) { try { await db.ref(`bookings/${bookingId}/voiceArrivedSent`).set(true); } catch (_) {} }
}

// ---------- WIRING - the ONLY trigger you need ----------
// Paste inside your existing onBookingChanged, or use this as the trigger.
// NOTE: there is NO sendSmsWorldwide() call anywhere in this wiring.
// Every other status (accepted, start work, work done, client OK, cash,
// rating, cancel) falls through and does NOTHING on Arkesel - no SMS, no call.
//
//   exports.onBookingChanged = functions.database.ref('bookings/{bookingId}')
//     .onWrite(async (change, context) => {
//       const bookingId = context.params.bookingId;
//       const b = change.after.val(); if (!b) return null;
//       const before = change.before.val() || {};
//       const status = String(b.status || '').toLowerCase();
//       if (status === 'pending' && !before.bookingId) await voiceNewOffer(bookingId, b);
//       if (status === 'arrived' && String(before.status || '').toLowerCase() !== 'arrived') await voiceNurseArrived(bookingId, b);
//       return null;
//     });
//
// CHECKLIST AFTER DEPLOY (1 test booking):
//   [ ] Nurse phone rings with Call 1, client phone silent
//   [ ] Nurse taps Arrived -> client phone rings with Call 2, nurse phone silent
//   [ ] NO SMS arrives on either phone for any step
//   [ ] Firebase logs show "SMS BLOCKED" if any old code path tried to SMS
//   [ ] Arkesel dashboard shows 2 voice calls, 0 SMS for that booking
