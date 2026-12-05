'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const rendererPath = require.resolve('../vendor/stremio/assRenderer');
require(rendererPath);
const wait = () => {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return {promise, resolve};
};
function fakeASS(overrides = {}) {
  return {load: async () => {}, destroy: async () => {}, setTime() {}, ...overrides};
}
function presentationWith(...renderers) {
  const renderer = require.cache[rendererPath];
  const original = renderer.exports;
  delete require.cache[require.resolve('../src/Presentation.cjs')];
  renderer.exports = () => renderers.shift();
  try {
    const {Presentation} = require('../src/Presentation.cjs');
    return new Presentation({}, {firstChild: null});
  } finally {
    renderer.exports = original;
    delete require.cache[require.resolve('../src/Presentation.cjs')];
  }
}
function select(presentation, format, track, signal = new AbortController().signal) {
  return presentation.prepare({text: format === 'vtt' ? 'WEBVTT' : '[Script Info]', format, track, fonts: [], updating: false, signal});
}

test('retiring an ASS renderer cannot replace a newer track', async () => {
  const retiring = wait();
  const started = wait();
  const old = fakeASS({destroy: () => { started.resolve(); return retiring.promise; }});
  const replacement = fakeASS();
  const presentation = presentationWith(old, replacement);
  await select(presentation, 'ass', 'original');
  const pending = new AbortController();
  const stale = select(presentation, 'vtt', 'old-vtt', pending.signal);
  await started.promise;
  pending.abort();
  const latest = select(presentation, 'ass', 'new-ass');
  retiring.resolve();
  await Promise.all([stale, latest]);
  assert.equal(presentation.format, 'ass');
  assert.equal(presentation.track, 'new-ass');
  assert.equal(presentation.ass, replacement);
});

test('clearing captions wins over a VTT switch that is retiring ASS', async () => {
  const retiring = wait();
  const started = wait();
  const old = fakeASS({destroy: () => { started.resolve(); return retiring.promise; }});
  const presentation = presentationWith(old);
  await select(presentation, 'ass', 'original');
  const pending = new AbortController();
  const stale = select(presentation, 'vtt', 'old-vtt', pending.signal);
  await started.promise;
  pending.abort();
  presentation.clear();
  retiring.resolve();
  await stale;
  assert.equal(presentation.format, null);
  assert.equal(presentation.cues, null);
});
