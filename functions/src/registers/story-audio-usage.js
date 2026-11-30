// Historias que usan una canción del catálogo o un audio original, para la cuadrícula de la ficha
// de pista del viewer. Índice: storyAudioUsage/{clave}/stories/{ownerId}_{storyId}.
const {onRequest, onDocumentWritten, admin} = require('../bootstrap');
const {setProxyCors, verifyFirebaseAuth, parseJsonBody} = require('../helpers');
const {buildViewerContext, canViewerSeeStory} = require('../helpers/feed');
const {validId, audioKeys, trackKey, originalKey} = require('../helpers/story-audio');

const db = () => admin.firestore();
const PAGE = 60;
const SCAN = 120;

const usageRef = (key, ownerId, storyId) => db().doc(`storyAudioUsage/${key}/stories/${ownerId}_${storyId}`);

const indexStoryAudioUsage = onDocumentWritten(
  {document: 'users/{ownerId}/stories/{storyId}', maxInstances: 3, retry: false},
  async (event) => {
    const {ownerId, storyId} = event.params;
    const before = event.data?.before?.exists ? event.data.before.data() : null;
    const after = event.data?.after?.exists ? event.data.after.data() : null;
    const oldKeys = audioKeys(ownerId, storyId, before);
    const newKeys = audioKeys(ownerId, storyId, after);
    if (oldKeys.size === 0 && newKeys.size === 0) return;

    const batch = db().batch();
    for (const key of oldKeys) {
      if (!newKeys.has(key)) batch.delete(usageRef(key, ownerId, storyId));
    }
    if (after) {
      const expiresAt = after.expirationDate || admin.firestore.Timestamp.fromMillis(Date.now() + 24 * 3600 * 1000);
      const createdAt = after.timestamp || admin.firestore.FieldValue.serverTimestamp();
      for (const key of newKeys) {
        batch.set(usageRef(key, ownerId, storyId), {ownerId, storyId, createdAt, expiresAt});
      }
    }
    await batch.commit();
  },
);

function thumbnail(mediaItem) {
  if (!mediaItem || typeof mediaItem !== 'object') return null;
  if (typeof mediaItem.thumbnailUrl === 'string' && mediaItem.thumbnailUrl) return mediaItem.thumbnailUrl;
  return mediaItem.type === 'image' && typeof mediaItem.url === 'string' ? mediaItem.url : null;
}

const getStoryAudioStories = onRequest(
  {cpu: 'gcf_gen1', memory: '256MiB', concurrency: 1, maxInstances: 2, timeoutSeconds: 30},
  async (req, res) => {
    setProxyCors(res);
    res.set('Cache-Control', 'private, no-store');
    if (req.method === 'OPTIONS') return res.status(204).send('');
    if (req.method !== 'POST') return res.status(405).json({error: 'method_not_allowed'});
    const uid = await verifyFirebaseAuth(req, res);
    if (!uid) return;
    try {
      const body = parseJsonBody(req) || {};
      const key = body.audioId != null ? originalKey(body.audioId) : trackKey(body.trackId);
      if (!key) return res.status(400).json({error: 'invalid_audio'});

      const now = admin.firestore.Timestamp.now();
      const usage = await db().collection(`storyAudioUsage/${key}/stories`)
        .where('expiresAt', '>', now).orderBy('expiresAt', 'desc').limit(SCAN).get();
      if (usage.empty) return res.json({items: []});

      const context = await buildViewerContext(uid);
      const authors = new Map();
      const author = (id) => {
        if (!authors.has(id)) authors.set(id, db().doc(`users/${id}`).get());
        return authors.get(id);
      };

      const items = await Promise.all(usage.docs.map(async (doc) => {
        const {ownerId, storyId} = doc.data();
        if (!validId(ownerId) || !validId(storyId)) return null;
        const [storySnap, authorSnap] = await Promise.all([
          db().doc(`users/${ownerId}/stories/${storyId}`).get(), author(ownerId),
        ]);
        if (!storySnap.exists || !authorSnap.exists) return null;
        const story = storySnap.data();
        const authorData = authorSnap.data();
        if (story.expirationDate?.toMillis && story.expirationDate.toMillis() <= Date.now()) return null;
        if (story.isArchived === true || story.moderationState === 'hidden' ||
            story.mediaItem?.moderationState === 'hidden') return null;
        if (!audioKeys(ownerId, storyId, story).has(key)) return null;
        if (!(await canViewerSeeStory({...story, authorId: ownerId}, uid, context, authorData))) return null;
        return {
          kind: 'story',
          id: storyId,
          ownerId,
          username: String(authorData.username || ''),
          profileImageURL: authorData.profileImagePath || null,
          thumbnailURL: thumbnail(story.mediaItem),
          mediaType: story.mediaItem?.type === 'video' ? 'video' : 'image',
          createdAt: story.timestamp?.toMillis ? story.timestamp.toMillis() : null,
        };
      }));

      const visible = items.filter(Boolean)
        .sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0))
        .slice(0, PAGE);
      res.json({items: visible});
    } catch (error) {
      console.error('getStoryAudioStories', error);
      res.status(503).json({error: 'audio_unavailable'});
    }
  },
);

module.exports = {indexStoryAudioUsage, getStoryAudioStories};
