// Aviso al equipo cuando llegan comentarios desde la app y notificación de lanzamiento del resumen anual.
const {onDocumentCreated, onSchedule, admin, TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID} = require('../bootstrap');
const {sendTelegramTextOrPhoto, escapeTelegramHtml, withAndroidShade, ANDROID_FCM_CHANNELS} = require('../helpers');

const CATEGORY_LABELS = {
  bug: '🐞 Algo no funciona',
  idea: '💡 Idea o sugerencia',
  safety: '🛡️ SEGURIDAD',
  other: '💬 Otra cosa',
};

const onFeedbackCreated = onDocumentCreated(
  {document: 'feedback/{feedbackId}', secrets: [TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID], retry: false},
  async (event) => {
    const data = event.data?.data();
    if (!data) return;
    const user = data.userId ? await admin.firestore().doc(`users/${data.userId}`).get() : null;
    const username = user?.exists ? user.get('username') : null;
    const lines = [
      `<b>${escapeTelegramHtml(CATEGORY_LABELS[data.category] || data.category || 'Comentario')}</b>`,
      `De: ${username ? `@${escapeTelegramHtml(username)}` : escapeTelegramHtml(data.userId || '—')}`,
      `${escapeTelegramHtml(data.platform || '')} ${escapeTelegramHtml(data.appVersion || '')} · ${escapeTelegramHtml(data.device || '')}`,
      '',
      escapeTelegramHtml(String(data.message || '').slice(0, 3500)),
    ];
    if (data.category === 'safety') lines.unshift('🚨 <b>Revisar cuanto antes</b>');
    await sendTelegramTextOrPhoto({text: lines.join('\n')});
  },
);

// Lanzamiento del resumen anual: un único envío al tema al que se suscriben las versiones que
// ya lo incluyen (las antiguas no tienen los textos y verían las claves sin traducir).
const sendYearRecapLaunchPush = onSchedule(
  {schedule: '0 10 12 12 *', timeZone: 'Europe/Madrid', region: 'us-central1', retry: false},
  async () => {
    const ref = admin.firestore().doc('appConfig/yearRecap');
    const snap = await ref.get();
    const config = snap.exists ? snap.data() : null;
    const now = Date.now();
    const from = config?.availableFrom?.toMillis?.() ?? 0;
    const until = config?.availableUntil?.toMillis?.() ?? Infinity;
    if (!config || config.enabled !== true || now < from || now >= until) {
      console.log('Resumen anual no disponible: no se envía el aviso.');
      return;
    }
    const year = String(config.year || new Date().getFullYear());
    // Idempotencia: el aviso se envía una sola vez por año.
    const claimed = await admin.firestore().runTransaction(async (tx) => {
      const current = await tx.get(ref);
      if (current.get(`launchPushSentAt_${year}`)) return false;
      tx.update(ref, {[`launchPushSentAt_${year}`]: admin.firestore.FieldValue.serverTimestamp()});
      return true;
    });
    if (!claimed) return;

    const message = withAndroidShade({
      topic: `year_recap_${year}`,
      data: {type: 'year_recap', targetType: 'year_recap', targetId: year, year},
      apns: {
        headers: {'apns-collapse-id': `year_recap_${year}`},
        payload: {
          aps: {
            alert: {'title-loc-key': 'notification.yearRecap.title', 'loc-key': 'notification.yearRecap.body', 'loc-args': []},
            sound: 'default',
            'thread-id': 'year_recap',
          },
        },
      },
    }, {collapseKey: `year_recap_${year}`, threadId: 'year_recap', channel: ANDROID_FCM_CHANNELS.reminders});
    const id = await admin.messaging().send(message);
    console.log(`Aviso del resumen ${year} enviado al tema year_recap_${year}: ${id}`);
  },
);

module.exports = {onFeedbackCreated, sendYearRecapLaunchPush};
