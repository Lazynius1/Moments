// Reglas de Storage (S-17): «Ocultar mi contenido de», programados y carpetas antiguas.
// Ejecutar con `npm run test:rules:storage`.
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');

const skip = process.env.FIREBASE_STORAGE_EMULATOR_HOST ? false : 'necesita los emuladores (npm run test:rules:storage)';
const { initializeTestEnvironment, assertSucceeds, assertFails } = require('@firebase/rules-unit-testing');
const { ref, uploadBytes, getBytes, listAll } = require('firebase/storage');
const { doc, setDoc, Timestamp } = require('firebase/firestore');

let env;
const bytes = new Uint8Array([1, 2, 3]);
const file = (uid, p) => getBytes(ref(env.authenticatedContext(uid).storage(), p));
const media = (author, id) => `users/${author}/moments/${id}/media/a.jpg`;

test.before(async () => {
  if (skip) return;
  env = await initializeTestEnvironment({
    projectId: process.env.GCLOUD_PROJECT || 'demo-moments-rules',
    storage: { rules: fs.readFileSync(path.join(__dirname, '../../storage.rules'), 'utf8') }
  });
  await env.withSecurityRulesDisabled(async ctx => {
    const db = ctx.firestore();
    const put = (p, data) => setDoc(doc(db, p), data);
    await put('users/ana', { isActive: true, contentVisibilitySettings: { hiddenFromUsers: ['tapado'] } });
    await put('users/sinajustes', { isActive: true });
    await put('users/priv', { isActive: true, isPrivate: true, bestFriends: ['amigo', 'ex'] });
    await put('users/amigo/following/priv', { userId: 'priv' });
    const later = Timestamp.fromMillis(Date.now() + 3600000);
    const before = Timestamp.fromMillis(Date.now() - 3600000);
    const moments = {
      'ana/normal': {}, 'ana/futuro': { scheduledDate: later }, 'ana/pasado': { scheduledDate: before },
      'ana/nulo': { scheduledDate: null }, 'sinajustes/normal': {}, 'priv/mejores': { audience: 'bestFriends' }
    };
    for (const [key, extra] of Object.entries(moments)) {
      const [author, id] = key.split('/');
      await put(`users/${author}/moments/${id}`, { authorId: author, audience: 'everyone', ...extra });
      await uploadBytes(ref(ctx.storage(), media(author, id)), bytes, { contentType: 'image/jpeg' });
    }
    await put('users/ana/stories/s', { authorId: 'ana', audience: 'everyone' });
    await uploadBytes(ref(ctx.storage(), 'users/ana/stories/s/media/a.jpg'), bytes, { contentType: 'image/jpeg' });
    await uploadBytes(ref(ctx.storage(), 'processed_videos/moments/ana/futuro/v.mp4'), bytes, { contentType: 'video/mp4' });
    await uploadBytes(ref(ctx.storage(), 'images/x_ana.jpg'), bytes, { contentType: 'image/jpeg' });
    await uploadBytes(ref(ctx.storage(), 'videos/x_ana.mp4'), bytes, { contentType: 'video/mp4' });
  });
});
test.after(async () => { if (env) await env.cleanup(); });

test('S-17: el contenido visible se sigue abriendo', { skip }, async () => {
  for (const id of ['normal', 'pasado', 'nulo']) await assertSucceeds(file('otro', media('ana', id)));
  await assertSucceeds(file('otro', media('sinajustes', 'normal')));
  await assertSucceeds(file('otro', 'users/ana/stories/s/media/a.jpg'));
  await assertSucceeds(file('amigo', media('priv', 'mejores')));
});

test('S-17: ni a quien se lo ocultas, ni antes de publicarse', { skip }, async () => {
  await assertFails(file('tapado', media('ana', 'normal')));
  await assertFails(file('tapado', 'users/ana/stories/s/media/a.jpg'));
  await assertFails(file('otro', media('ana', 'futuro')));
  await assertFails(file('otro', 'processed_videos/moments/ana/futuro/v.mp4'));
  await assertSucceeds(file('ana', media('ana', 'futuro')));
  await assertSucceeds(file('ana', 'processed_videos/moments/ana/futuro/v.mp4'));
  await assertFails(file('ex', media('priv', 'mejores')));
});

test('S-17: las carpetas antiguas no se pueden recorrer, pero sus archivos se abren', { skip }, async () => {
  const storage = env.authenticatedContext('otro').storage();
  for (const folder of ['images', 'videos']) await assertFails(listAll(ref(storage, folder)));
  await assertSucceeds(file('otro', 'images/x_ana.jpg'));
  await assertSucceeds(file('otro', 'videos/x_ana.mp4'));
});
