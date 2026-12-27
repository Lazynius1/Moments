// Cálculo del resumen anual de un usuario («Tu año en Moments»). Solo lee datos del propio
// usuario o interacciones en las que participa; no usa mensajes de chat ni tiempo de uso.
const MONTHS = 12;

function dayParts(date, timeZone) {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', hourCycle: 'h23', weekday: 'short',
  }).formatToParts(date);
  const get = (type) => parts.find((p) => p.type === type)?.value;
  return {
    day: `${get('year')}-${get('month')}-${get('day')}`,
    month: Number(get('month')) - 1,
    hour: Number(get('hour')),
    weekday: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].indexOf(get('weekday')),
  };
}

const toDate = (value) => (value && typeof value.toDate === 'function' ? value.toDate() : null);

function longestStreak(days) {
  const sorted = [...days].sort();
  let best = 0;
  let current = 0;
  let previous = null;
  for (const day of sorted) {
    const time = Date.parse(`${day}T12:00:00Z`);
    current = previous !== null && time - previous === 86400000 ? current + 1 : 1;
    best = Math.max(best, current);
    previous = time;
  }
  return best;
}

function momentThumb(moment) {
  const items = Array.isArray(moment.mediaItems) ? moment.mediaItems : [];
  const first = items.find((item) => item && item.moderationState !== 'hidden') || null;
  if (first) return first.thumbnailUrl || (first.type === 'image' ? first.url : null) || null;
  return moment.imageUrl || moment.thumbnailUrl || null;
}

function isReel(moment) {
  const items = Array.isArray(moment.mediaItems) ? moment.mediaItems : [];
  const first = items[0];
  if (!first || first.type !== 'video' || items.length !== 1) return false;
  if (first.aspectRatio === '9:16') return true;
  const [w, h] = String(first.aspectRatio || '').split(':').map(Number);
  return w > 0 && h > 0 && w / h >= 0.5 && w / h <= 0.62;
}

function normalizePlace(name) {
  return String(name || '').split(',')[0].trim();
}

function personality(stats) {
  const candidates = [
    {id: 'explorer', score: stats.places.distinct >= 8 ? stats.places.distinct / 8 : 0},
    {id: 'storyteller', score: stats.stories.count >= 40 && stats.stories.count > stats.moments.count * 2 ? stats.stories.count / 40 : 0},
    {id: 'nightOwl', score: stats.activeHour !== null && (stats.activeHour >= 22 || stats.activeHour <= 3) ? 1.2 : 0},
    {id: 'earlyBird', score: stats.activeHour !== null && stats.activeHour >= 5 && stats.activeHour <= 9 ? 1.2 : 0},
    {id: 'inner', score: stats.closeShare >= 0.5 ? 1 + stats.closeShare : 0},
    {id: 'consistent', score: stats.longestStreak >= 5 ? stats.longestStreak / 5 : 0},
    {id: 'heart', score: stats.reactionsGiven >= 100 ? stats.reactionsGiven / 100 : 0},
  ].sort((a, b) => b.score - a.score);
  return candidates[0].score > 0 ? candidates[0].id : 'original';
}

/**
 * @param {FirebaseFirestore.Firestore} db
 * @param {string} uid
 * @param {{year: number, timeZone: string, excludedUserIds?: string[]}} options
 */
async function computeYearRecap(db, uid, {year, timeZone, excludedUserIds = []}) {
  const excluded = new Set(excludedUserIds);
  const start = new Date(Date.UTC(year, 0, 1) - 14 * 3600 * 1000);
  const end = new Date(Date.UTC(year + 1, 0, 1) + 14 * 3600 * 1000);
  const inYear = (date) => date && dayParts(date, timeZone).day.startsWith(`${year}-`);
  const user = db.doc(`users/${uid}`);

  const [momentsSnap, storiesSnap] = await Promise.all([
    user.collection('moments').where('timestamp', '>=', start).where('timestamp', '<', end).get(),
    user.collection('stories').where('timestamp', '>=', start).where('timestamp', '<', end).get(),
  ]);

  const days = new Set();
  const hours = new Array(24).fill(0);
  const weekdays = new Array(7).fill(0);
  const momentsByMonth = new Array(MONTHS).fill(0);
  const storiesByMonth = new Array(MONTHS).fill(0);
  const places = new Map();
  const pins = [];
  const people = new Map();
  const bump = (id, amount) => {
    if (!id || id === uid || excluded.has(id)) return;
    people.set(id, (people.get(id) || 0) + amount);
  };
  const addPlace = (name, lat, lng) => {
    const label = normalizePlace(name);
    if (!label) return;
    const key = label.toLowerCase();
    const entry = places.get(key) || {name: label, count: 0};
    entry.count += 1;
    places.set(key, entry);
    if (Number.isFinite(lat) && Number.isFinite(lng)) pins.push({lat, lng});
  };
  const track = (date) => {
    const parts = dayParts(date, timeZone);
    days.add(parts.day);
    hours[parts.hour] += 1;
    weekdays[parts.weekday] += 1;
    return parts;
  };

  let audienceTotal = 0;
  let audienceClose = 0;
  const moments = {count: 0, photos: 0, videos: 0, reels: 0, carousels: 0, first: null, top: null, reactionsReceived: 0, commentsReceived: 0};
  const yearMoments = [];
  const summaries = new Map();
  for (const doc of momentsSnap.docs) {
    const data = doc.data();
    const date = toDate(data.timestamp);
    if (!inYear(date)) continue;
    yearMoments.push(doc);
    const parts = track(date);
    moments.count += 1;
    momentsByMonth[parts.month] += 1;
    const items = Array.isArray(data.mediaItems) ? data.mediaItems : [];
    if (items.length > 1) moments.carousels += 1;
    if (isReel(data)) moments.reels += 1;
    else if (items.some((item) => item && item.type === 'video') || data.videoUrl) moments.videos += 1;
    else moments.photos += 1;
    const summary = {id: doc.id, thumbnailURL: momentThumb(data), date: date.toISOString(), reactions: 0, location: normalizePlace(data.location) || null};
    summaries.set(doc.id, summary);
    if (!moments.first || date < new Date(moments.first.date)) moments.first = summary;
    addPlace(data.location, data.locationCoordinate?.latitude, data.locationCoordinate?.longitude);
    audienceTotal += 1;
    if (data.audience && data.audience !== 'everyone') audienceClose += 1;
    for (const tagged of [...(data.taggedUsers || []), ...(data.mentionedUsers || [])]) bump(typeof tagged === 'string' ? tagged : tagged?.userId, 2);
    for (const item of items) for (const tag of (item?.tags || [])) bump(tag?.userId, 2);
  }

  const stories = {count: 0, chains: 0, topSong: null};
  const songs = new Map();
  for (const doc of storiesSnap.docs) {
    const data = doc.data();
    const date = toDate(data.timestamp);
    if (!inYear(date)) continue;
    const parts = track(date);
    stories.count += 1;
    storiesByMonth[parts.month] += 1;
    if (data.chainId) stories.chains += 1;
    audienceTotal += 1;
    if (data.audience && data.audience !== 'everyone') audienceClose += 1;
    for (const sticker of (Array.isArray(data.stickers) ? data.stickers : [])) {
      if (sticker?.type === 'location') addPlace(sticker.location, sticker.latitude, sticker.longitude);
      if (sticker?.type === 'mention') bump(sticker.mentionedUserId || sticker.userId, 1);
      const song = sticker?.music?.track;
      if (song?.id) {
        const entry = songs.get(String(song.id)) || {title: song.title || '', artist: song.artist || '', artworkURL: song.artworkURL || null, count: 0};
        entry.count += 1;
        songs.set(String(song.id), entry);
      }
    }
  }
  stories.topSong = [...songs.values()].sort((a, b) => b.count - a.count)[0] || null;

  // Interacciones recibidas en tus momentos del año (quién reacciona y comenta).
  await Promise.all(yearMoments.map(async (doc) => {
    const [reactions, comments] = await Promise.all([
      doc.ref.collection('reactions').select('userId').get(),
      doc.ref.collection('comments').select('authorId').get(),
    ]);
    reactions.docs.forEach((r) => bump(r.get('userId'), 1));
    comments.docs.forEach((c) => bump(c.get('authorId'), 2));
    // Los contadores del documento pueden desviarse; se cuentan las reacciones reales.
    const summary = summaries.get(doc.id);
    summary.reactions = reactions.docs.filter((r) => r.get('userId') !== uid).length;
    moments.reactionsReceived += summary.reactions;
    moments.commentsReceived += comments.docs.filter((c) => c.get('authorId') !== uid).length;
  }));
  for (const summary of summaries.values()) {
    if (summary.reactions > 0 && (!moments.top || summary.reactions > moments.top.reactions)) moments.top = summary;
  }

  // Interacciones que diste: reacciones y comentarios en momentos de otros.
  const givenInRange = (group, field, fields) => db.collectionGroup(group)
    .where(field, '==', uid).where('timestamp', '>=', start).where('timestamp', '<', end)
    .orderBy('timestamp', 'desc').select(...fields).get()
    .catch((error) => {
      console.warn(`yearRecap: ${group} query failed`, error);
      return null;
    });
  const signature = new Map();
  let reactionsGiven = 0;
  const [given, commented] = await Promise.all([
    // Orden descendente a propósito: es el del índice (userId/authorId + timestamp desc).
    givenInRange('reactions', 'userId', ['timestamp', 'reactionType', 'reaction']),
    givenInRange('comments', 'authorId', ['timestamp']),
  ]);
  for (const doc of given?.docs || []) {
    const segments = doc.ref.path.split('/');
    if (segments[0] !== 'users' || (segments[2] !== 'moments' && segments[2] !== 'stories')) continue;
    if (!inYear(toDate(doc.get('timestamp')))) continue;
    reactionsGiven += 1;
    bump(segments[1], 1);
    const type = doc.get('reactionType') || doc.get('reaction');
    if (typeof type === 'string') signature.set(type, (signature.get(type) || 0) + 1);
  }
  for (const doc of commented?.docs || []) {
    const segments = doc.ref.path.split('/');
    if (segments[0] === 'users' && inYear(toDate(doc.get('timestamp')))) bump(segments[1], 2);
  }

  const [echoesSnap, followersSnap, visitsCount] = await Promise.all([
    db.collection('echoes').where('participantIds', 'array-contains', uid).get().catch(() => null),
    user.collection('followers').where('timestamp', '>=', start).where('timestamp', '<', end).count().get().catch(() => null),
    user.collection('visits').where('timestamp', '>=', start).where('timestamp', '<', end).count().get().catch(() => null),
  ]);
  const echoes = {count: 0, places: []};
  for (const doc of echoesSnap?.docs || []) {
    if (!inYear(toDate(doc.get('createdAt')))) continue;
    echoes.count += 1;
    const name = normalizePlace(doc.get('locationName'));
    if (name && !echoes.places.includes(name)) echoes.places.push(name);
  }

  const topIds = [...people.entries()].sort((a, b) => b[1] - a[1]).slice(0, 8).map(([id]) => id);
  const profiles = await Promise.all(topIds.map((id) => db.doc(`users/${id}`).get()));
  const topPeople = profiles
    .filter((snap) => snap.exists && snap.get('isActive') !== false)
    .slice(0, 5)
    .map((snap) => ({userId: snap.id, username: snap.get('username') || '', profileImageURL: snap.get('profileImagePath') || null}));

  const maxIndex = (list) => (list.some((v) => v > 0) ? list.indexOf(Math.max(...list)) : null);
  const byMonth = momentsByMonth.map((value, i) => value + storiesByMonth[i]);
  const placeList = [...places.values()].sort((a, b) => b.count - a.count);
  const stats = {
    year,
    timeZone,
    moments,
    stories,
    activeDays: days.size,
    longestStreak: longestStreak(days),
    byMonth,
    momentsByMonth,
    storiesByMonth,
    topMonth: maxIndex(byMonth),
    activeHour: maxIndex(hours),
    activeWeekday: maxIndex(weekdays),
    places: {distinct: places.size, top: placeList.slice(0, 3), pins: pins.slice(0, 200)},
    topPeople,
    reactionsGiven,
    signatureReaction: [...signature.entries()].sort((a, b) => b[1] - a[1])[0]?.[0] || null,
    echoes,
    newFollowers: followersSnap ? followersSnap.data().count : null,
    profileVisits: visitsCount ? visitsCount.data().count : null,
    closeShare: audienceTotal ? audienceClose / audienceTotal : 0,
  };
  stats.personality = personality(stats);
  stats.isLight = moments.count + stories.count < 3;
  delete stats.closeShare;
  return stats;
}

module.exports = {computeYearRecap};
