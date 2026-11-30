const crypto = require('crypto');
function validId(value) { return typeof value === 'string' && /^[A-Za-z0-9_-]{1,160}$/.test(value); }
function audioId(ownerId, storyId, stickerId) {
  return crypto.createHash('sha256').update(`${ownerId}:${storyId}:${stickerId}`).digest('hex');
}
function savingReason(story, author, sticker) {
  if (story.audience !== 'everyone' || author.isPrivate === true) return 'audience';
  if (!sticker.originalAudioId && story.interactionSettings?.allowOriginalAudioReuse !== true) return 'creator';
  return null;
}
function sourceObject(url, bucket, ownerId, storyId) {
  try {
    const parsed = new URL(url);
    if (parsed.protocol !== 'https:' || parsed.hostname !== 'firebasestorage.googleapis.com') return null;
    const parts = parsed.pathname.match(/^\/v0\/b\/([^/]+)\/o\/(.+)$/);
    if (!parts || decodeURIComponent(parts[1]) !== bucket) return null;
    const object = decodeURIComponent(parts[2]);
    const prefix = `users/${ownerId}/stories/${storyId}/audio/`;
    return object.startsWith(prefix) && /^[A-Za-z0-9_-]+\.m4a$/.test(object.slice(prefix.length)) ? object : null;
  } catch { return null; }
}
function trackKey(trackId) {
  const id = String(trackId ?? '').trim();
  return /^[A-Za-z0-9_.:-]{1,120}$/.test(id) ? `track_${id.replace(/[.:]/g, '-')}` : null;
}

function originalKey(id) {
  return typeof id === 'string' && /^[a-f0-9]{64}$/.test(id) ? `original_${id}` : null;
}

/** Claves de audio de una historia: canción del catálogo y/o audio original (propio o reutilizado). */
function audioKeys(ownerId, storyId, story) {
  const keys = new Set();
  for (const sticker of (story && Array.isArray(story.stickers) ? story.stickers : [])) {
    if (!sticker || typeof sticker !== 'object') continue;
    const track = sticker.music && sticker.music.track;
    const fromTrack = track ? trackKey(track.id) : null;
    if (fromTrack) keys.add(fromTrack);
    if (sticker.type === 'audio' && sticker.audioURL && validId(sticker.stickerId)) {
      const id = sticker.originalAudioId || audioId(ownerId, storyId, sticker.stickerId);
      const fromAudio = originalKey(id);
      if (fromAudio) keys.add(fromAudio);
    }
  }
  return keys;
}

module.exports = {validId, audioId, savingReason, sourceObject, trackKey, originalKey, audioKeys};
