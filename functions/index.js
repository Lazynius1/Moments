/**
 * Cloud Functions entrypoint — thin re-export layer.
 */

const registers = [
  require('./src/registers/media'),
  require('./src/registers/incognito-export'),
  require('./src/registers/triggers-engagement'),
  require('./src/registers/triggers-social'),
  require('./src/registers/triggers-profile-stats'),
  require('./src/registers/triggers-messaging'),
  require('./src/registers/http-message-requests-v2'),
  require('./src/registers/triggers-cleanup'),
  require('./src/registers/http-account'),
  require('./src/registers/http-feed'),
  require('./src/registers/http-story-music'),
  require('./src/registers/http-story-audio'),
  require('./src/registers/story-audio-usage'),
  require('./src/registers/http-year-recap'),
  require('./src/registers/triggers-feedback-recap'),
  require('./src/registers/http-search'),
  require('./src/registers/http-groups'),
  require('./src/registers/http-messaging'),
  require('./src/registers/http-account-batch'),
  require('./src/registers/http-auth-cleanup'),
  require('./src/registers/http-auth-lookup'),
  require('./src/registers/http-account-email'),
  require('./src/registers/triggers-compliance'),
  require('./src/registers/triggers-private-account')
];

for (const register of registers) {
  Object.assign(exports, register);
}
