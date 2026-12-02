// Listas de momentos e historias ajenas: reglas actuales (fase 1) y reglas de la fase 2
// (firestore.fase2.rules, sin desplegar). Ejecutar con `npm run test:rules:fase2`.
//
// - Las consultas NUEVAS de las apps (iOS 2.34 / Android 1.4.1), filtradas por las audiencias
//   que el lector puede ver, funcionan con las dos versiones de las reglas y no devuelven
//   nada que el lector no deba ver.
// - Con la fase 2, las consultas ANTIGUAS sin filtro de audiencia (o de caducidad en
//   historias) se rechazan, igual que pedir audiencias o listas que no le corresponden.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const EMULATOR = process.env.FIRESTORE_EMULATOR_HOST;
const skip = EMULATOR ? false : 'FIRESTORE_EMULATOR_HOST no definido (usa npm run test:rules:fase2)';

const { initializeTestEnvironment, assertSucceeds, assertFails } = require('@firebase/rules-unit-testing');
const {
  doc, getDoc, getDocs, setDoc, collection, collectionGroup, query, where, orderBy, limit, Timestamp
} = require('firebase/firestore');

const RULES = {
  fase1: path.join(__dirname, '../../firestore.rules'),
  fase2: path.join(__dirname, '../../firestore.fase2.rules')
};
const envs = {};

const newUser = (uid, overrides = {}) => ({
  id: uid, username: uid, isPrivate: false, isActive: true, bestFriends: [], blockedUsers: [], ...overrides
});

const inOneHour = () => Timestamp.fromMillis(Date.now() + 3600000);
const minutesAgo = m => Timestamp.fromMillis(Date.now() - m * 60000);

// Contenido de alice: un momento y una historia por audiencia, más una historia caducada,
// un momento fijado solo para mejores amigos y una parte de cadena pública.
const CONTENT = [
  ['e', 'everyone', {}],
  ['m', 'mutuals', {}],
  ['b', 'bestFriends', {}],
  ['l1', 'customList', { customListId: 'l1' }],
  ['l3', 'customList', { customListId: 'l3' }],
  ['cu', 'custom', {}],
  ['o', 'onlyMe', {}]
];

async function seedAll(env) {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async ctx => {
    const db = ctx.firestore();
    await setDoc(doc(db, 'users/alice'), newUser('alice', { bestFriends: ['carol'] }));
    for (const uid of ['bob', 'carol', 'dave', 'eve']) await setDoc(doc(db, `users/${uid}`), newUser(uid));
    await setDoc(doc(db, 'users/alice'), newUser('alice', {
      bestFriends: ['carol'], contentVisibilitySettings: { hiddenFromUsers: ['eve'] }
    }));
    await setDoc(doc(db, 'users/bob/mutuals/alice'), { userId: 'alice' });
    await setDoc(doc(db, 'users/alice/mutuals/bob'), { userId: 'bob' });
    await setDoc(doc(db, 'users/alice/customAudienceLists/l1'), { name: 'uno', members: ['bob'], createdAt: Timestamp.now() });
    await setDoc(doc(db, 'users/alice/customAudienceLists/l3'), { name: 'tres', members: ['carol'], createdAt: Timestamp.now() });
    await setDoc(doc(db, 'users/alice/customAudiences/moment_cu'), { contentType: 'moment', allowedUsers: ['bob'] });
    await setDoc(doc(db, 'users/alice/customAudiences/story_cu'), { contentType: 'story', allowedUsers: ['bob'] });
    for (const [id, audience, extra] of CONTENT) {
      await setDoc(doc(db, `users/alice/moments/${id}`),
        { authorId: 'alice', audience, timestamp: Timestamp.now(), isPinned: id === 'b', ...extra });
      await setDoc(doc(db, `users/alice/stories/${id}`),
        { authorId: 'alice', audience, mediaItem: { url: 'u' }, timestamp: Timestamp.now(), expirationDate: inOneHour(), ...extra });
    }
    await setDoc(doc(db, 'users/alice/stories/caducada'),
      { authorId: 'alice', audience: 'everyone', mediaItem: { url: 'u' }, timestamp: minutesAgo(1500), expirationDate: minutesAgo(120) });
    await setDoc(doc(db, 'users/alice/stories/cadena1'), {
      authorId: 'alice', audience: 'everyone', mediaItem: { url: 'u' }, timestamp: Timestamp.now(), expirationDate: inOneHour(),
      chainId: 'ch1', chainPosition: 1, chainTitle: 'cadena'
    });
  });
}

// Lo que cada lector puede ver de alice según las apps (ContentAudienceScope).
const SCOPES = {
  bob: { audiences: ['everyone', 'mutuals'], lists: ['l1'] },
  carol: { audiences: ['everyone', 'bestFriends'], lists: ['l3'] },
  dave: { audiences: ['everyone'], lists: [] }
};

// Consultas NUEVAS tal cual las hacen las apps (VisibleContentQueries en iOS y Android).
function newAppQueries(db, viewer, owner, { audiences, lists }) {
  const moments = collection(db, `users/${owner}/moments`);
  const stories = collection(db, `users/${owner}/stories`);
  const now = Timestamp.now();
  const since = minutesAgo(7 * 24 * 60);
  const q = {
    // Ámbito: listas del autor en las que está el lector y su documento de mutuo.
    listasDelLector: query(collection(db, `users/${owner}/customAudienceLists`), where('members', 'array-contains', viewer), limit(30)),
    // Perfil (respaldo del backend), guardados antiguos y feed por autor.
    perfilFijados: query(moments, where('audience', 'in', audiences), where('isPinned', '==', true), limit(50)),
    perfilRecientes: query(moments, where('audience', 'in', audiences), orderBy('timestamp', 'desc'), limit(50)),
    // Contador de «nuevos» en Siguiendo y Echo.
    contadorRecientes: query(moments, where('audience', 'in', audiences), where('timestamp', '>', since), orderBy('timestamp', 'desc'), limit(10)),
    echo: query(moments, where('audience', 'in', audiences), where('timestamp', '>', since), orderBy('timestamp', 'desc'), limit(50)),
    // Feed de respaldo por lotes (collectionGroup).
    feedLote: query(collectionGroup(db, 'moments'), where('authorId', 'in', [owner]), where('audience', 'in', audiences),
      orderBy('timestamp', 'desc'), limit(20)),
    // Anillos, bandeja, visor y precarga de historias.
    historiasActivas: query(stories, where('audience', 'in', audiences), where('expirationDate', '>', now), orderBy('timestamp')),
    historiasSinOrden: query(stories, where('audience', 'in', audiences), where('expirationDate', '>', now)),
    historiasPrecarga: query(stories, where('audience', 'in', audiences), where('expirationDate', '>', now),
      orderBy('timestamp', 'desc'), limit(5)),
    // Cadena: primera parte en la colección del autor (ahora con audience).
    cadenaPrimeraParte: query(stories, where('chainId', '==', 'ch1'), where('audience', '==', 'everyone'),
      where('chainPosition', '==', 1), limit(1))
  };
  if (lists.length) {
    q.perfilFijadosListas = query(moments, where('audience', '==', 'customList'), where('customListId', 'in', lists),
      where('isPinned', '==', true), limit(50));
    q.perfilRecientesListas = query(moments, where('audience', '==', 'customList'), where('customListId', 'in', lists),
      orderBy('timestamp', 'desc'), limit(50));
    q.feedListas = query(moments, where('audience', '==', 'customList'), where('customListId', 'in', lists),
      orderBy('timestamp', 'desc'), limit(20));
    q.historiasListas = query(stories, where('audience', '==', 'customList'), where('customListId', 'in', lists),
      where('expirationDate', '>', now), orderBy('timestamp'));
  }
  return q;
}

// Consultas ANTIGUAS (2.33 / 1.4.0 y anteriores) sobre contenido ajeno.
function oldAppQueries(db, owner) {
  return {
    perfilFijados: query(collection(db, `users/${owner}/moments`), where('isPinned', '==', true), limit(50)),
    perfilRecientes: query(collection(db, `users/${owner}/moments`), orderBy('timestamp', 'desc'), limit(50)),
    contadorRecientes: query(collection(db, `users/${owner}/moments`), where('timestamp', '>', minutesAgo(10080)), limit(10)),
    feedLote: query(collectionGroup(db, 'moments'), where('authorId', 'in', [owner]), orderBy('timestamp', 'desc'), limit(20)),
    historiasActivas: query(collection(db, `users/${owner}/stories`), where('expirationDate', '>', Timestamp.now()), orderBy('timestamp')),
    historiasTodas: query(collection(db, `users/${owner}/stories`), orderBy('timestamp', 'desc')),
    cadenaPrimeraParteSinAudiencia: query(collection(db, `users/${owner}/stories`), where('chainId', '==', 'ch1'),
      where('chainPosition', '==', 1), limit(1))
  };
}

// Consultas del dueño sobre lo suyo: no cambian y siguen funcionando.
function ownerQueries(db, owner) {
  const stories = collection(db, `users/${owner}/stories`);
  return {
    perfilRecientes: query(collection(db, `users/${owner}/moments`), orderBy('timestamp', 'desc'), limit(50)),
    archivoMomentos: query(collection(db, `users/${owner}/moments`), where('isArchived', '==', true), orderBy('archivedAt', 'desc'), limit(30)),
    historiasActivas: query(stories, where('expirationDate', '>', Timestamp.now()), orderBy('timestamp')),
    archivoHistorias: query(stories, where('expirationDate', '<', Timestamp.now()), orderBy('expirationDate', 'desc'),
      orderBy('timestamp', 'desc'), limit(24)),
    todasLasHistorias: query(stories, orderBy('timestamp', 'desc')),
    feedPropio: query(collectionGroup(db, 'moments'), where('authorId', '==', owner), orderBy('timestamp', 'desc'), limit(20)),
    feedPropioIn: query(collectionGroup(db, 'moments'), where('authorId', 'in', [owner]), orderBy('timestamp', 'desc'), limit(20))
  };
}

// Consultas de cadenas (collectionGroup), sin cambios.
function chainQueries(db) {
  return {
    cadena: query(collectionGroup(db, 'stories'), where('chainId', '==', 'ch1'), where('audience', '==', 'everyone'),
      orderBy('chainPosition'), limit(10)),
    primeraParteGlobal: query(collectionGroup(db, 'stories'), where('chainId', '==', 'ch1'), where('audience', '==', 'everyone'),
      where('chainPosition', '==', 1), limit(1))
  };
}

const idsOf = snap => snap.docs.map(d => d.id).sort();
const as = (fase, uid) => envs[fase].authenticatedContext(uid).firestore();

test.before(async () => {
  if (skip) return;
  const [host, port] = EMULATOR.split(':');
  for (const [fase, file] of Object.entries(RULES)) {
    envs[fase] = await initializeTestEnvironment({
      projectId: `demo-moments-${fase}`,
      firestore: { host, port: Number(port), rules: fs.readFileSync(file, 'utf8') }
    });
  }
});

test.beforeEach(async () => {
  if (skip) return;
  for (const env of Object.values(envs)) await seedAll(env);
});

test.after(async () => {
  for (const env of Object.values(envs)) await env.cleanup();
});

for (const fase of Object.keys(RULES)) {
  test(`${fase}: las consultas nuevas funcionan y solo traen lo que cada lector puede ver`, { skip }, async () => {
    const expectedMoments = {
      bob: ['e', 'l1', 'm'],
      carol: ['b', 'e', 'l3'],
      dave: ['e']
    };
    for (const [viewer, scope] of Object.entries(SCOPES)) {
      const db = as(fase, viewer);
      for (const [name, q] of Object.entries(newAppQueries(db, viewer, 'alice', scope))) {
        await assertSucceeds(getDocs(q), `${viewer}/${name}`);
      }
      // El ámbito lo calculan las apps así.
      const lists = idsOf(await getDocs(newAppQueries(db, viewer, 'alice', scope).listasDelLector));
      assert.deepStrictEqual(lists, scope.lists, `${viewer}: listas`);
      const q = newAppQueries(db, viewer, 'alice', scope);
      const moments = [...idsOf(await getDocs(q.perfilRecientes)),
        ...(q.perfilRecientesListas ? idsOf(await getDocs(q.perfilRecientesListas)) : [])].sort();
      assert.deepStrictEqual(moments, expectedMoments[viewer], `${viewer}: momentos`);
      const stories = [...idsOf(await getDocs(q.historiasActivas)),
        ...(q.historiasListas ? idsOf(await getDocs(q.historiasListas)) : [])].filter(id => id !== 'cadena1').sort();
      assert.deepStrictEqual(stories, expectedMoments[viewer], `${viewer}: historias (sin caducadas)`);
    }
    await assertSucceeds(getDoc(doc(as(fase, 'bob'), 'users/bob/mutuals/alice')));
  });

  test(`${fase}: el dueño sigue listando todo lo suyo (archivo incluido)`, { skip }, async () => {
    for (const [name, q] of Object.entries(ownerQueries(as(fase, 'alice'), 'alice'))) {
      await assertSucceeds(getDocs(q), name);
    }
    const all = await getDocs(ownerQueries(as(fase, 'alice'), 'alice').todasLasHistorias);
    assert.ok(idsOf(all).includes('caducada') && idsOf(all).includes('o'));
  });

  test(`${fase}: las cadenas públicas siguen funcionando`, { skip }, async () => {
    for (const [name, q] of Object.entries(chainQueries(as(fase, 'dave')))) {
      await assertSucceeds(getDocs(q), name);
    }
  });

  test(`${fase}: "ocultar mi contenido de" bloquea también las consultas nuevas`, { skip }, async () => {
    const db = as(fase, 'eve');
    const q = newAppQueries(db, 'eve', 'alice', SCOPES.dave);
    for (const name of ['perfilFijados', 'perfilRecientes', 'feedLote', 'historiasActivas', 'echo']) {
      await assertFails(getDocs(q[name]), name);
    }
  });

  test(`${fase}: pedir audiencias o listas que no le corresponden falla`, { skip }, async () => {
    const dave = as(fase, 'dave');
    await assertFails(getDocs(query(collection(dave, 'users/alice/moments'), where('audience', 'in', ['everyone', 'bestFriends']))));
    await assertFails(getDocs(query(collection(dave, 'users/alice/moments'), where('audience', 'in', ['everyone', 'mutuals']))));
    await assertFails(getDocs(query(collection(dave, 'users/alice/moments'), where('audience', '==', 'onlyMe'))));
    const bob = as(fase, 'bob');
    await assertFails(getDocs(query(collection(bob, 'users/alice/moments'),
      where('audience', '==', 'customList'), where('customListId', 'in', ['l1', 'l3']))));
    await assertFails(getDocs(query(collection(bob, 'users/alice/stories'),
      where('audience', '==', 'customList'), where('customListId', '==', 'l3'), where('expirationDate', '>', Timestamp.now()))));
  });
}

test('fase1: (fuga actual, documentada) las consultas antiguas devuelven todo', { skip }, async () => {
  const db = as('fase1', 'dave');
  const old = oldAppQueries(db, 'alice');
  assert.ok(idsOf(await getDocs(old.perfilRecientes)).includes('o'), 'momento Solo yo en la lista');
  assert.ok(idsOf(await getDocs(old.historiasTodas)).includes('caducada'), 'historia caducada en la lista');
  // Las apps antiguas siguen funcionando hasta activar la fase 2.
  for (const [name, q] of Object.entries(old)) await assertSucceeds(getDocs(q), name);
});

test('fase2: las consultas antiguas sin filtro de audiencia se rechazan', { skip }, async () => {
  for (const viewer of ['bob', 'carol', 'dave']) {
    for (const [name, q] of Object.entries(oldAppQueries(as('fase2', viewer), 'alice'))) {
      await assertFails(getDocs(q), `${viewer}/${name}`);
    }
  }
});

test('fase2: historias ajenas solo activas (1 h de margen por relojes atrasados)', { skip }, async () => {
  const stories = collection(as('fase2', 'dave'), 'users/alice/stories');
  await assertFails(getDocs(query(stories, where('audience', '==', 'everyone'))));
  await assertFails(getDocs(query(stories, where('audience', '==', 'everyone'), where('expirationDate', '>', minutesAgo(120)))));
  await assertSucceeds(getDocs(query(stories, where('audience', '==', 'everyone'), where('expirationDate', '>', minutesAgo(30)))));
  // Las lecturas sueltas no cambian.
  await assertSucceeds(getDoc(doc(as('fase2', 'dave'), 'users/alice/stories/e')));
  await assertFails(getDoc(doc(as('fase2', 'dave'), 'users/alice/stories/o')));
  await assertSucceeds(getDoc(doc(as('fase2', 'bob'), 'users/alice/moments/cu')));
});

test('fase2: feed por lotes con varios autores y una audiencia común', { skip }, async () => {
  await envs.fase2.withSecurityRulesDisabled(async ctx => {
    const db = ctx.firestore();
    await setDoc(doc(db, 'users/zoe'), newUser('zoe'));
    await setDoc(doc(db, 'users/zoe/moments/z1'), { authorId: 'zoe', audience: 'everyone', timestamp: Timestamp.now() });
    await setDoc(doc(db, 'users/zoe/moments/z2'), { authorId: 'zoe', audience: 'mutuals', timestamp: Timestamp.now() });
  });
  const dave = as('fase2', 'dave');
  const ok = await getDocs(query(collectionGroup(dave, 'moments'), where('authorId', 'in', ['alice', 'zoe']),
    where('audience', 'in', ['everyone']), orderBy('timestamp', 'desc'), limit(20)));
  assert.deepStrictEqual(idsOf(ok), ['e', 'z1']);
  // bob es mutuo de alice pero no de zoe: no puede pedir mutuals para los dos a la vez.
  await assertFails(getDocs(query(collectionGroup(as('fase2', 'bob'), 'moments'), where('authorId', 'in', ['alice', 'zoe']),
    where('audience', 'in', ['everyone', 'mutuals']), orderBy('timestamp', 'desc'), limit(20))));
});
