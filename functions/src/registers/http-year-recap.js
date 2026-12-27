// «Tu año en Moments»: calcula el resumen anual del usuario al abrirlo y lo guarda en
// users/{uid}/yearRecap/{year}. Se enciende con appConfig/yearRecap; previewUserIds lo ve antes.
const {onRequest, admin} = require('../bootstrap');
const {setProxyCors, verifyFirebaseAuth, parseJsonBody} = require('../helpers');
const {computeYearRecap} = require('../helpers/year-recap');

const db = () => admin.firestore();
const CACHE_MS = 6 * 3600 * 1000;
// Cada cálculo lee miles de documentos: ni `refresh` ni cambiar de zona horaria lo repiten antes.
const MIN_RECOMPUTE_MS = 10 * 60 * 1000;

/** ¿Se puede responder con lo guardado? */
function canServeCached({exists, ageMs, sameTimeZone, refresh}) {
  if (!exists) return false;
  if (ageMs < MIN_RECOMPUTE_MS) return true;
  return ageMs < CACHE_MS && sameTimeZone && !refresh;
}

function validTimeZone(value) {
  if (typeof value !== 'string' || value.length > 64) return null;
  try {
    new Intl.DateTimeFormat('en', {timeZone: value});
    return value;
  } catch {
    return null;
  }
}

/** Disponible para este usuario según la configuración remota. */
function isAvailable(config, uid, now = Date.now()) {
  if (!config) return false;
  if (Array.isArray(config.previewUserIds) && config.previewUserIds.includes(uid)) return true;
  if (config.enabled !== true) return false;
  const from = config.availableFrom?.toMillis ? config.availableFrom.toMillis() : null;
  const until = config.availableUntil?.toMillis ? config.availableUntil.toMillis() : null;
  return (from === null || now >= from) && (until === null || now < until);
}

const getYearRecap = onRequest(
  {cpu: 'gcf_gen1', memory: '512MiB', concurrency: 1, maxInstances: 5, timeoutSeconds: 120},
  async (req, res) => {
    setProxyCors(res);
    res.set('Cache-Control', 'private, no-store');
    if (req.method === 'OPTIONS') return res.status(204).send('');
    if (req.method !== 'POST') return res.status(405).json({error: 'method_not_allowed'});
    const uid = await verifyFirebaseAuth(req, res);
    if (!uid) return;
    try {
      const body = parseJsonBody(req) || {};
      const configSnap = await db().doc('appConfig/yearRecap').get();
      const config = configSnap.exists ? configSnap.data() : null;
      if (!isAvailable(config, uid)) return res.json({available: false});

      const year = Number(config.year) || new Date().getUTCFullYear();
      const timeZone = validTimeZone(body.timeZone) || 'Europe/Madrid';
      const userSnap = await db().doc(`users/${uid}`).get();
      if (!userSnap.exists || userSnap.get('isActive') === false) return res.json({available: false});

      const cacheRef = db().doc(`users/${uid}/yearRecap/${year}`);
      const cached = await cacheRef.get();
      const serveCached = canServeCached({
        exists: cached.exists,
        ageMs: Date.now() - (cached.get('computedAt')?.toMillis?.() || 0),
        sameTimeZone: cached.get('timeZone') === timeZone,
        refresh: body.refresh === true,
      });
      if (serveCached) return res.json({available: true, recap: cached.get('recap')});

      const recap = await computeYearRecap(db(), uid, {
        year,
        timeZone,
        excludedUserIds: Array.isArray(config.excludedUserIds) ? config.excludedUserIds : [],
      });
      recap.username = String(userSnap.get('username') || '');
      recap.profileImageURL = userSnap.get('profileImagePath') || null;
      recap.generatedAt = Date.now();
      await cacheRef.set({recap, timeZone, computedAt: admin.firestore.FieldValue.serverTimestamp()});
      res.json({available: true, recap});
    } catch (error) {
      console.error('getYearRecap', error);
      res.status(503).json({error: 'recap_unavailable'});
    }
  },
);

module.exports = {getYearRecap};
// No enumerable: index.js exporta como función todo lo que sea enumerable.
Object.defineProperty(module.exports, '_canServeCached', {value: canServeCached});
