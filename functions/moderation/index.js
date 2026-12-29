const { sightenginePayloadToSignals } = require('./adapters/sightengine');
const { rekognitionLabelsToSignals } = require('./adapters/rekognition');
const { openAIModerationToSignals } = require('./adapters/openai');
const { DEFAULT_POLICY, evaluateModerationPolicy } = require('./policy');
const { warningModerationDecision } = require('./decisions');

function createImageModerationService({
  callSightengineModeration,
  callRekognitionModeration,
  callOpenAIImageModeration,
  loadPolicy = async () => DEFAULT_POLICY,
  forceProvider = null
}) {
  const providers = [
    {
      name: 'sightengine',
      readSignals: async (imageBuffer) => ({
        signals: sightenginePayloadToSignals(await callSightengineModeration(imageBuffer))
      })
    },
    {
      name: 'rekognition',
      readSignals: async (imageBuffer) => {
        const payload = await callRekognitionModeration(imageBuffer);
        return {
          signals: rekognitionLabelsToSignals(payload.ModerationLabels || []),
          details: { moderationModelVersion: payload.ModerationModelVersion || null }
        };
      }
    },
    {
      name: 'openai',
      readSignals: async (imageBuffer) => ({
        signals: openAIModerationToSignals(await callOpenAIImageModeration(imageBuffer))
      })
    }
  ];
  const forced = providers.filter((provider) => provider.name === forceProvider);
  const activeProviders = forced.length > 0 ? forced : providers;

  async function moderateImageBufferWithFallback(imageBuffer) {
    let policy = DEFAULT_POLICY;
    try {
      policy = await loadPolicy();
    } catch (error) {
      console.warn('moderation policy load failed, using defaults:', error.message);
    }

    // El motivo se queda en los registros: `details` llega a la app.
    const failedProviders = [];

    for (const provider of activeProviders) {
      try {
        const { signals, details = {} } = await provider.readSignals(imageBuffer);
        return evaluateModerationPolicy(signals, policy, {
          provider: provider.name,
          details: {
            ...details,
            fallbackUsed: failedProviders.length > 0,
            ...(failedProviders.length > 0 ? { failedProviders } : {})
          }
        });
      } catch (error) {
        failedProviders.push(provider.name);
        console.warn(`moderation provider ${provider.name} failed: ${error?.name || 'Error'}: ${error?.message || 'unknown'}`);
      }
    }

    console.error(`moderation unavailable: all providers failed (${failedProviders.join(', ')})`);
    return warningModerationDecision(
      'Revisión manual pendiente por indisponibilidad temporal del sistema de moderación',
      'system_error',
      {
        provider: 'fallback_unavailable',
        visualScore: 0,
        combinedScore: 0,
        details: {
          fallbackUsed: true,
          failedProviders
        }
      }
    );
  }

  return {
    moderateImageBufferWithFallback
  };
}

module.exports = {
  createImageModerationService,
  sightenginePayloadToSignals,
  rekognitionLabelsToSignals,
  openAIModerationToSignals,
  evaluateModerationPolicy,
  DEFAULT_POLICY
};
