// Arreglos rápidos de la auditoría de diciembre de 2026 (S-04, F-01, F-02, C-08).
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const { admin } = require('../src/bootstrap');
const compliance = require('../src/registers/triggers-compliance');
const recap = require('../src/registers/http-year-recap');
const feed = require('../src/helpers/feed');
const { visibleEntries } = require('../src/helpers/for-you-feed');

function fakeDb(docs) {
  const ref = p => ({
    path: p,
    get: async () => ({ exists: p in docs, get: f => docs[p]?.[f] }),
    delete: async () => { delete docs[p]; }
  });
  return {
    collection: c => ({ doc: id => ref(`${c}/${id}`) }),
    runTransaction: async fn => fn({ get: r => r.get(), delete: r => { delete docs[r.path]; } })
  };
}

async function rollback(docs, uid, username) {
  const auth = admin.auth;
  Object.defineProperty(admin, 'auth', { configurable: true, value: () => ({ deleteUser: async () => {} }) });
  try { await compliance._rollbackInvalidRegistration(fakeDb(docs), uid, username); }
  finally { Object.defineProperty(admin, 'auth', { configurable: true, value: auth }); }
  return docs;
}

test('S-04: un registro inválido no borra el nombre de otra persona', async () => {
  const docs = await rollback({ 'users/malo': {}, 'usernames/victima': { userId: 'victima1' } }, 'malo', 'Victima');
  assert.deepEqual(Object.keys(docs), ['usernames/victima']);
});

test('S-04: sí libera su propia reserva, y un nombre raro no impide borrar la ficha', async () => {
  assert.deepEqual(await rollback({ 'users/a': {}, 'usernames/ana': { userId: 'a' } }, 'a', 'Ana'), {});
  for (const raro of ['a/b', '', null, 7, {}]) assert.deepEqual(await rollback({ 'users/a': {} }, 'a', raro), {});
});

test('los ayudantes de prueba no se despliegan como funciones', () => {
  assert.deepEqual(Object.keys(compliance), ['onUserRegistrationCompliance']);
  assert.deepEqual(Object.keys(recap), ['getYearRecap']);
});

test('F-01: el aviso de reacción declara isVanishMessage antes de usarlo', () => {
  const src = fs.readFileSync(path.join(__dirname, '../src/registers/triggers-messaging.js'), 'utf8');
  const block = src.slice(src.indexOf("'notification.chatReaction.multiple'"));
  const declared = block.indexOf('const isVanishMessage');
  assert.ok(declared > 0 && declared < block.indexOf('isVanishMessage ?'));
});

test('F-02: un momento malformado no tumba Explorar', async t => {
  const make = (id, extra) => ({
    id, exists: true, ref: { path: `users/ana/moments/${id}` },
    data: () => ({ authorId: 'ana', audience: 'everyone', timestamp: 1, ...extra })
  });
  t.mock.method(feed, 'batchLoadAuthorDocs', async () => new Map([['ana', { isActive: true }]]));
  const db = { doc: p => ({ path: p }), getAll: async (...refs) => refs.map(() => ({ exists: false })) };
  const ctx = { mutedUsers: new Set(), blockedUsers: new Set(), following: new Set(), followers: new Set() };
  const entries = await visibleEntries(db, 'yo', ctx, [
    make('malo', { mediaItems: [null] }),
    make('mixto', { mediaItems: [null, { url: 'https://x/a.jpg' }] }),
    make('bueno', { mediaItems: [{ url: 'https://x/b.jpg' }] })
  ], 'explore');
  assert.deepEqual(entries.map(e => e.doc.id), ['mixto', 'bueno']);
});

test('C-08: refresh y cambio de zona no recalculan antes de 10 minutos', () => {
  const min = 60 * 1000;
  const can = o => recap._canServeCached({ exists: true, ageMs: min, sameTimeZone: true, refresh: false, ...o });
  assert.equal(can({ refresh: true }), true);
  assert.equal(can({ sameTimeZone: false }), true);
  assert.equal(can({ exists: false }), false);
  assert.equal(can({ ageMs: 11 * min, refresh: true }), false);
  assert.equal(can({ ageMs: 11 * min, sameTimeZone: false }), false);
  assert.equal(can({ ageMs: 60 * min }), true);
  assert.equal(can({ ageMs: 7 * 60 * min }), false);
});
