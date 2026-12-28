// Recorre una consulta por tandas y se queda solo con lo que el lector puede ver.
// Los cursores que salen al cliente se construyen con estas entradas, nunca con un
// documento oculto: así no revelan ni cuántos hay ni de qué fecha son.
async function collectVisible(query, { need, keep, chunk = 60, maxScan = 2000 }) {
  const entries = [];
  let scanned = 0;
  let last = null;
  while (entries.length < need && scanned < maxScan) {
    const size = Math.min(chunk, maxScan - scanned);
    const snap = await (last ? query.startAfter(last) : query).limit(size).get();
    scanned += snap.docs.length;
    entries.push(...await keep(snap.docs));
    if (snap.docs.length < size) break;
    last = snap.docs[snap.docs.length - 1];
  }
  return { entries, scanned };
}

module.exports = { collectVisible };
