/* Operational backfill. Writes only the server-owned storyAudioUsage index for active stories.
 * Usage: node scripts/backfill-story-audio-usage.js PROJECT [--firebase-cli /absolute/path/to/firebase-tools/lib] [--dry-run]
 * ADC is the default; the CLI option reuses the signed-in deployer's credential in memory.
 */
const admin = require('firebase-admin');
const path = require('path');
const projectId = process.argv[2];
if (!projectId || !/^[a-z][a-z0-9-]+$/.test(projectId)) throw new Error('Provide a project ID');
const dryRun = process.argv.includes('--dry-run');
const cliOption = process.argv.indexOf('--firebase-cli');
let credential = admin.credential.applicationDefault();
if (cliOption >= 0) {
  const auth = require(path.join(process.argv[cliOption + 1], 'auth'));
  const account = auth.getProjectDefaultAccount(path.resolve(__dirname, '../..'));
  if (!account) throw new Error('Sign in to Firebase CLI first');
  credential = { getAccessToken: async () => {
    const token = await auth.getAccessToken(account.tokens.refresh_token, ['https://www.googleapis.com/auth/cloud-platform']);
    return { access_token: token.access_token, expires_in: Math.max(60, Math.floor(((token.expires_at || Date.now() + 3600000) - Date.now()) / 1000)) };
  } };
}
admin.initializeApp({ projectId, credential });
const { audioKeys } = require('../src/helpers/story-audio');

async function main() {
  const db = admin.firestore();
  const now = admin.firestore.Timestamp.now();
  const active = await db.collectionGroup('stories').where('expirationDate', '>', now).get();
  let indexed = 0;
  let writes = 0;
  let batch = db.batch();
  for (const doc of active.docs) {
    const ownerId = doc.ref.parent.parent?.id;
    if (!ownerId || doc.ref.parent.parent.parent.id !== 'users') continue;
    const story = doc.data();
    const keys = audioKeys(ownerId, doc.id, story);
    if (keys.size === 0) continue;
    indexed += 1;
    for (const key of keys) {
      batch.set(db.doc(`storyAudioUsage/${key}/stories/${ownerId}_${doc.id}`), {
        ownerId, storyId: doc.id, createdAt: story.timestamp || now, expiresAt: story.expirationDate,
      });
      writes += 1;
      if (writes % 400 === 0 && !dryRun) { await batch.commit(); batch = db.batch(); }
    }
  }
  if (!dryRun && writes % 400 !== 0) await batch.commit();
  console.log(`${active.size} active stories, ${indexed} with audio, ${writes} index entries${dryRun ? ' (dry run)' : ''}.`);
}
main().catch((error) => { console.error(error.message); process.exit(1); });
