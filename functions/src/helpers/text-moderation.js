const { admin } = require('../bootstrap');
const { callOpenAIModeration } = require('./moderation');

// Mismas categorías graves que en el audio de los vídeos.
const SEVERE = ['sexual/minors', 'violence/graphic', 'harassment/threatening', 'hate/threatening'];

function textOf(snapshot) {
  const text = snapshot?.exists ? snapshot.data()?.textMoment?.text : null;
  return typeof text === 'string' ? text.trim() : '';
}

/**
 * Revisa el texto de un momento al crearlo o al cambiarlo. Lo grave se oculta para todos
 * menos el autor, como las fotos; lo dudoso sigue visible. Los dos quedan pendientes de revisión.
 */
async function moderateTextMoment(event) {
  const text = textOf(event.data?.after);
  if (!text || text === textOf(event.data?.before)) return;

  const { userId, momentId } = event.params;
  const result = (await callOpenAIModeration(text)).results?.[0];
  if (result?.flagged !== true) return;

  const flagged = Object.keys(result.categories || {}).filter(name => result.categories[name] === true);
  const severe = flagged.some(name => SEVERE.includes(name));
  const reason = severe ? 'Texto ofensivo o dañino detectado' : 'Texto potencialmente sensible detectado';
  const category = 'text_toxic';
  const score = Math.max(0, ...flagged.map(name => Number(result.category_scores?.[name]) || 0));
  const details = { provider: 'openai', text, categories: flagged };
  const now = admin.firestore.FieldValue.serverTimestamp();

  const db = admin.firestore();
  const momentRef = db.doc(`users/${userId}/moments/${momentId}`);
  await db.runTransaction(async transaction => {
    const current = await transaction.get(momentRef);
    // Borrado, vuelto a editar o ya oculto: no hay nada que cambiar.
    if (textOf(current) !== text || current.data().isModerationHidden === true) return;

    transaction.update(momentRef, {
      moderatedAt: now,
      moderatedBy: 'auto_moderation',
      moderationReason: severe ? reason : `Advertencia: ${reason}`,
      moderationCategory: category,
      moderationDetails: details,
      combinedScore: score,
      reviewRequired: true,
      isModerationHidden: severe,
      ...(severe ? {
        originalAudience: current.data().audience || 'everyone',
        audience: 'onlyMe',
        canRestore: true,
        confidence: score >= 0.9 ? 'very_high' : score >= 0.7 ? 'high' : 'medium'
      } : {})
    });

    transaction.set(db.collection('moderationReviewQueue').doc(), {
      status: 'pending',
      reviewSource: severe ? 'auto_hidden' : 'auto_warning',
      userId,
      contentId: momentId,
      contentType: 'moment',
      moderationScope: 'post',
      mediaURL: '',
      mediaType: 'text',
      reason,
      category,
      provider: 'openai',
      fallbackUsed: false,
      contentVisible: !severe,
      combinedScore: score,
      details,
      createdAt: now,
      updatedAt: now
    });

    if (!severe) return;
    transaction.set(db.collection(`users/${userId}/notifications`).doc(`moderation_${momentId}_${Date.now()}`), {
      type: 'mediaModeration',
      senderId: 'system_moderation',
      senderUsername: 'Moments',
      moderationType: 'full',
      moderationScope: 'post',
      moderatedMediaCount: 0,
      totalMediaCount: 0,
      momentId,
      timestamp: now,
      isPending: true
    });
  });
}

module.exports = { moderateTextMoment };
