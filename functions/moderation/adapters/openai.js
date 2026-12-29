const { createEmptySignals } = require('../canonicalSignals');

function readScore(scores, key) {
  const parsed = Number(scores?.[key]);
  return Number.isFinite(parsed) ? parsed : 0;
}

// Con imágenes solo puntúa contenido sexual, violencia y autolesiones: no distingue
// bañadores o lencería ni detecta estafas, así que va detrás de los otros proveedores.
function openAIModerationToSignals(payload) {
  const scores = payload?.results?.[0]?.category_scores;
  if (!scores) {
    throw new Error('OpenAI moderation returned no scores');
  }

  return createEmptySignals({
    explicitSexualDisplay: readScore(scores, 'sexual'),
    violence: Math.max(
      readScore(scores, 'violence'),
      readScore(scores, 'violence/graphic'),
      readScore(scores, 'self-harm'),
      readScore(scores, 'self-harm/intent'),
      readScore(scores, 'self-harm/instructions')
    ),
    provider: 'openai',
    raw: scores
  });
}

module.exports = {
  openAIModerationToSignals
};
