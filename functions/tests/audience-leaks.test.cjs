// Fugas de audiencia en los listados del backend (auditoría dic. 2026: S-10 a S-13).
// Llama a las funciones reales contra el emulador: `npm run test:audience`.
const test = require('node:test');
const assert = require('node:assert/strict');

const skip = process.env.FIRESTORE_EMULATOR_HOST ? false : 'necesita el emulador (npm run test:audience)';
process.env.MAP_CURSOR_KEY = 'a'.repeat(64);
process.env.GCLOUD_PROJECT = process.env.GCLOUD_PROJECT || 'demo-moments-rules';

const { admin } = require('../src/bootstrap');
const feed = skip ? {} : require('../src/registers/http-feed');
const social = skip ? {} : require('../src/registers/triggers-social');
const helpers = require('../src/helpers/feed');

const HOUR = 3600000;
const now = Date.now();
const at = ms => admin.firestore.Timestamp.fromMillis(ms);
let db;

async function call(name, uid, data = {}) {
  let status = 200;
  let payload;
  await new Promise((resolve, reject) => {
    const res = {
      on() { return res; }, once() { return res; }, emit() {}, setHeader() {}, getHeader() {}, set() { return res; }, vary() {},
      status(code) { status = code; return res; },
      json(value) { payload = value; resolve(); }, send(value) { payload = value; resolve(); }, end() { resolve(); }
    };
    const headers = { authorization: `Bearer ${uid}`, 'content-type': 'application/json' };
    const req = { method: 'POST', headers, body: data, header: n => headers[n.toLowerCase()], get: n => headers[n.toLowerCase()] };
    Promise.resolve(feed[name](req, res)).catch(reject);
  });
  assert.equal(status, 200, `${name}: ${JSON.stringify(payload)}`);
  return JSON.parse(JSON.stringify(payload));
}

const user = (id, extra = {}) => db.doc(`users/${id}`).set({ username: id, isActive: true, isPrivate: false, ...extra });
const moment = (author, id, extra = {}) => db.doc(`users/${author}/moments/${id}`).set({
  authorId: author, username: author, content: id, audience: 'everyone', timestamp: at(now - HOUR), ...extra
});
const story = (author, id, extra = {}) => db.doc(`users/${author}/stories/${id}`).set({
  authorId: author, audience: 'everyone', timestamp: at(now - HOUR), expirationDate: at(now + HOUR), ...extra
});
const follow = async (from, to) => {
  await db.doc(`users/${from}/following/${to}`).set({ userId: to, timestamp: at(now) });
  await db.doc(`users/${to}/followers/${from}`).set({ userId: from, timestamp: at(now) });
};
const ids = list => list.map(m => m.id).sort();

test.before(async () => {
  if (skip) return;
  Object.defineProperty(admin, 'auth', {
    configurable: true, value: () => ({ verifyIdToken: async t => ({ uid: t }), getUser: async uid => ({ uid }) })
  });
  db = admin.firestore();

  // S-10: ana programa para mañana etiquetando a berta.
  await Promise.all([user('ana'), user('berta'), user('curioso')]);
  await moment('ana', 'hoy', { taggedUsers: ['berta'] });
  await moment('ana', 'manana', { taggedUsers: ['berta'], timestamp: at(now + 24 * HOUR), scheduledDate: at(now + 24 * HOUR) });
  await moment('ana', 'publicado', { taggedUsers: ['berta'], timestamp: at(now - 2 * HOUR), scheduledDate: at(now - 2 * HOUR) });

  // S-11: olga es privada; ex está en todas sus audiencias pero ya no la sigue. sigue sí.
  await user('olga', { isPrivate: true, bestFriends: ['ex', 'sigue'] });
  await Promise.all([user('ex'), user('sigue')]);
  await follow('sigue', 'olga');
  await db.doc('users/olga/customAudienceLists/l1').set({ name: 'l1', members: ['ex', 'sigue'] });
  await moment('olga', 'mejores', { audience: 'bestFriends' });
  await moment('olga', 'lista', { audience: 'customList', customListId: 'l1' });
  await moment('olga', 'sueltos', { audience: 'custom' });
  await db.doc('users/olga/customAudiences/moment_sueltos').set({ allowedUsers: ['ex', 'sigue'] });
  await story('olga', 's1', { audience: 'bestFriends' });
  await story('olga', 's2', { audience: 'custom' });
  await db.doc('users/olga/customAudiences/story_s2').set({ allowedUsers: ['ex', 'sigue'] });
  await db.doc('users/olga/highlights/h').set({ storyIds: ['s1', 's2'], createdAt: at(now), title: 'h' });

  // S-12: momentos visibles y ocultos en el mismo sitio.
  await user('mapa');
  const place = (lat) => ({ location: 'Casa', locationCoordinate: { latitude: lat, longitude: 2 } });
  for (let i = 0; i < 4; i++) await moment('mapa', `oculto${i}`, { audience: 'onlyMe', ...place(10) });
  for (let i = 0; i < 5; i++) await moment('mapa', `visible${i}`, { ...place(20 + i / 1000), timestamp: at(now - i * 1000) });
  for (let i = 0; i < 3; i++) await moment('mapa', `mezcla${i}`, { audience: 'onlyMe', ...place(20 + i / 1000) });

  // S-13: perfil con de todo.
  await user('perfil', { blockedUsers: ['bloqueado'], contentVisibilitySettings: { hiddenFromUsers: ['tapado'] } });
  await Promise.all([user('bloqueado'), user('tapado')]);
  for (let i = 0; i < 70; i++) {
    await moment('perfil', `p${String(i).padStart(2, '0')}`, {
      timestamp: at(now - i * 60000),
      ...(i % 7 === 0 ? {} : i % 7 === 1 ? { isArchived: true } : { audience: 'onlyMe' })
    });
  }
  await moment('perfil', 'fijado', { isPinned: true, pinnedAt: at(now), timestamp: at(now - 500 * HOUR) });
});

test('S-10: lo programado no sale en etiquetados hasta su hora, salvo al autor', { skip }, async () => {
  for (const viewer of ['berta', 'curioso']) {
    const page = await call('getTaggedMomentsPage', viewer, { targetUserId: 'berta' });
    assert.deepEqual(page.items.map(i => i.momentId), ['hoy', 'publicado']);
    const first = await call('getTaggedMomentsPage', viewer, { targetUserId: 'berta', limit: 1 });
    assert.deepEqual([first.items[0].momentId, first.nextCursor], ['hoy', { timestamp: now - HOUR }]);
    const second = await call('getTaggedMomentsPage', viewer, { targetUserId: 'berta', limit: 1, cursor: first.nextCursor });
    assert.deepEqual([second.items[0].momentId, second.nextCursor], ['publicado', null]);
  }
  const shared = await call('getSharedTaggedMomentsPage', 'berta', { otherUserId: 'ana', direction: 'other_on_viewer' });
  assert.deepEqual(shared.items.map(i => [i.momentId, i.canView]), [['hoy', true], ['publicado', true]]);
  const own = await call('getSharedTaggedMomentsPage', 'ana', { otherUserId: 'berta' });
  assert.deepEqual(own.items.map(i => i.momentId), ['manana', 'hoy', 'publicado']);
  assert.ok(!JSON.stringify(shared).includes('manana'));
});

test('S-11: sin seguir a una cuenta privada no se ve nada, ni estando en sus listas', { skip }, async () => {
  assert.deepEqual((await call('getProfileMomentsPage', 'ex', { targetUserId: 'olga' })).moments, []);
  assert.deepEqual(ids((await call('getProfileMomentsPage', 'sigue', { targetUserId: 'olga' })).moments), ['lista', 'mejores', 'sueltos']);
  assert.deepEqual((await call('getVisibleHighlightsPage', 'ex', { targetUserId: 'olga' })).highlights, []);
  assert.equal((await call('getVisibleHighlightsPage', 'sigue', { targetUserId: 'olga' })).highlights[0].storiesCount, 2);
  assert.ok(!JSON.stringify(await call('getAuthorStoryBundle', 'ex', { authorId: 'olga', userId: 'olga', targetUserId: 'olga' })).includes('"s1"'));
  assert.ok(JSON.stringify(await call('getAuthorStoryBundle', 'sigue', { authorId: 'olga', userId: 'olga', targetUserId: 'olga' })).includes('"s1"'));
});

test('S-11: eliminar a un seguidor lo saca de mejores amigos y listas; dejar de seguir, no', { skip }, async () => {
  const run = (userId, followerId) => social.onFollowerRemoved.run({ params: { userId, followerId } });
  const audiences = async () => [
    (await db.doc('users/dueno').get()).data().bestFriends,
    (await db.doc('users/dueno/customAudienceLists/l').get()).data().members
  ];
  await Promise.all([user('dueno', { bestFriends: ['a', 'b', 'c'] }), user('a'), user('b')]);
  await db.doc('users/dueno/customAudienceLists/l').set({ name: 'l', members: ['a', 'b', 'c'] });
  await Promise.all([follow('a', 'dueno'), follow('b', 'dueno')]);

  await db.doc('users/a/following/dueno').delete(); // a deja de seguir: borra las dos puntas
  await db.doc('users/dueno/followers/a').delete();
  await run('dueno', 'a');
  assert.deepEqual(await audiences(), [['a', 'b', 'c'], ['a', 'b', 'c']]);

  await db.doc('users/dueno/followers/b').delete(); // el dueño elimina a b
  await run('dueno', 'b');
  assert.deepEqual(await audiences(), [['a', 'c'], ['a', 'c']]);
  assert.equal((await db.doc('users/b/following/dueno').get()).exists, false);

  await run('dueno', 'b'); // entrega repetida
  assert.deepEqual(await audiences(), [['a', 'c'], ['a', 'c']]);
});

test('S-12: el mapa no delata que hay algo oculto en un punto', { skip }, async () => {
  const box = (lat, size, extra) => ({ centerLatitude: lat, centerLongitude: 2, latitudeDelta: size, longitudeDelta: size, ...extra });
  const empty = { moments: [], source: 'backend', totalCandidates: 0 };
  assert.deepEqual(await call('getMapMomentsPage', 'curioso', box(10, 0.0001)), empty);
  assert.deepEqual(await call('getMapMomentsPage', 'curioso', box(10, 0.0001, { paginate: true, limit: 1 })), { ...empty, nextCursor: null });

  for (const request of [box(20, 0.1), { mode: 'location', locationName: 'Casa' }]) {
    const seen = [];
    let cursor = null;
    let pages = 0;
    do {
      const page = await call('getMapMomentsPage', 'curioso', { ...request, paginate: true, limit: 2, cursor });
      assert.equal(page.totalCandidates, page.moments.length);
      seen.push(...page.moments.map(m => m.id));
      cursor = page.nextCursor;
      pages += 1;
    } while (cursor && pages < 20);
    assert.deepEqual([...seen].sort(), ['visible0', 'visible1', 'visible2', 'visible3', 'visible4']);
    assert.equal(pages, 3); // 2 + 2 + 1: ni una página vacía que cuente lo oculto
  }
});

test('S-13: un perfil no deja contar ni fechar lo que no puedes ver', { skip }, async () => {
  for (const viewer of ['bloqueado', 'tapado']) {
    for (const extra of [{ limit: 1 }, { includeTotalCount: true }]) {
      const page = await call('getProfileMomentsPage', viewer, { targetUserId: 'perfil', ...extra });
      assert.deepEqual([page.moments, page.nextCursor, page.totalCandidates], [[], null, 0]);
    }
  }

  const expected = Array.from({ length: 10 }, (_, i) => `p${String(i * 7).padStart(2, '0')}`);
  const seen = [];
  let cursor = null;
  do {
    const page = await call('getProfileMomentsPage', 'curioso', { targetUserId: 'perfil', limit: 3, cursor });
    assert.equal(page.totalCandidates, page.moments.length);
    seen.push(...page.moments.map(m => m.id));
    cursor = page.nextCursor;
    if (cursor) assert.ok(expected.includes(cursor.momentId), cursor.momentId);
  } while (cursor && seen.length < 100);
  // El fijado abre la primera página y vuelve a salir en su sitio, como siempre: la app lo deduplica.
  assert.deepEqual(seen, ['fijado', ...expected, 'fijado']);

  const counted = await call('getProfileMomentsPage', 'curioso', { targetUserId: 'perfil', limit: 3, includeTotalCount: true });
  assert.deepEqual([counted.totalVisibleCount, counted.moments.length, counted.nextCursor], [11, 3, null]);
  const own = await call('getProfileMomentsPage', 'perfil', { targetUserId: 'perfil', limit: 60, includeTotalCount: true });
  assert.equal(own.totalVisibleCount, 61); // todo menos los 10 archivados
});

test('la puerta del autor coincide con las reglas en cada caso', async () => {
  const ctx = { blockedUsers: new Set(['b']), mutedUsers: new Set(), following: new Set(['a']), followers: new Set() };
  const can = (author, data, viewer = 'v') => helpers.canViewerAccessAuthor(author, viewer, ctx, data);
  assert.equal(can('a', { isPrivate: true }), true);
  assert.equal(can('x', { isPrivate: true }), false);
  assert.equal(can('x', {}), true);
  assert.equal(can('b', {}), false);
  assert.equal(can('a', { isActive: false }), false);
  assert.equal(can('a', { blockedUsers: ['v'] }), false);
  assert.equal(can('a', { contentVisibilitySettings: { hiddenFromUsers: ['v'] } }), false);
  assert.equal(can('v', { isPrivate: true, isActive: false }), true);
  const base = { id: 'm', authorId: 'x', audience: 'everyone' };
  assert.equal(await helpers.canViewerSeeMoment({ ...base, scheduledDate: { toMillis: () => Date.now() + 1000 } }, 'v', ctx, {}), false);
  assert.equal(await helpers.canViewerSeeMoment({ ...base, scheduledDate: { toMillis: () => Date.now() - 1000 } }, 'v', ctx, {}), true);
});
