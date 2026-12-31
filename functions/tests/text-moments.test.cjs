'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { serializeMoment, canClientShowMoment } = require('../src/helpers/feed');

const hidden = {
  authorId: 'a', content: '', mediaItems: [],
  textMoment: { text: 'secreto', font: 'elegant', color: 'pink', hidden: true }
};

test('las apps sin momentos de texto no los reciben', () => {
  assert.equal(canClientShowMoment(hidden, {}), false);
  assert.equal(canClientShowMoment(hidden, undefined), false);
  assert.equal(canClientShowMoment(hidden, { supportsTextMoments: true }), true);
  assert.equal(canClientShowMoment({ content: 'foto' }, {}), true);
});

test('el texto oculto nunca viaja en los campos que leen las versiones anteriores', () => {
  const { textMoment, ...rest } = serializeMoment('m', hidden);
  assert.deepEqual(textMoment, hidden.textMoment);
  assert.equal(JSON.stringify(rest).includes('secreto'), false);
});

test('un momento normal o mal formado no lleva texto', () => {
  assert.equal(serializeMoment('m', { content: 'hola' }).textMoment, null);
  assert.equal(serializeMoment('m', { textMoment: { text: '  ' } }).textMoment, null);
  assert.equal(serializeMoment('m', { textMoment: 'x' }).textMoment, null);
});
