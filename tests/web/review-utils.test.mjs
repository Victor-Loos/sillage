import test from 'node:test';
import assert from 'node:assert/strict';
import { parseLines, countWords, isScalarBoundary, validIssueRange, filterIssues, safeExternalURL, errorMessage } from '../../apps/server/sillage_server/web/review-utils.mjs';

test('UTF-16 positions preserve emoji and exact source citations', () => {
  const text = '😀 Les lettre';
  assert.equal(validIssueRange(text, { start: 7, length: 6, original: 'lettre' }), true);
  assert.equal(validIssueRange(text, { start: 6, length: 6, original: 'lettre' }), false);
  assert.equal(isScalarBoundary(text, 1), false);
  assert.equal(validIssueRange(text, { start: 1, length: 1 }), false);
  assert.equal(validIssueRange(text, { start: -1, length: 1 }), false);
  assert.equal(validIssueRange(text, { start: 3, length: 200 }), false);
});
test('combining accents remain unchanged for range checks', () => {
  const text = 'un e\u0301te\u0301';
  assert.equal(validIssueRange(text, { start: 3, length: 5, original: 'e\u0301te\u0301' }), true);
  assert.equal(validIssueRange(text, { start: 3, length: 5, original: 'été' }), false);
});
test('preferences split lines, preserve spelling and remove duplicates', () => {
  assert.deepEqual(parseLines(' Sillage\r\n\nma-règle\nSillage\n'), ['Sillage', 'ma-règle']);
});
test('word counts handle French apostrophes and accents', () => {
  assert.equal(countWords('L’été, c’est-à-dire aujourd’hui.'), 3);
  assert.equal(countWords('  😀  '), 0);
});
test('category and severity filters combine', () => {
  const a = { category: 'grammar', severity: 'error' }, b = { category: 'style', severity: 'info' };
  assert.deepEqual(filterIssues([a,b], 'grammar', 'error'), [a]);
  assert.deepEqual(filterIssues([a,b], 'grammar', 'info'), []);
});
test('source links reject script and local filesystem URLs', () => {
  assert.equal(safeExternalURL('javascript:alert(1)'), null);
  assert.equal(safeExternalURL('file:///etc/passwd'), null);
  assert.equal(safeExternalURL('https://fr.wiktionary.org/wiki/mot'), 'https://fr.wiktionary.org/wiki/mot');
});
test('structured API failures are readable without reflecting arbitrary objects', () => {
  assert.equal(errorMessage({error:{message:'Révision obsolète'}}, 'Erreur'), 'Révision obsolète');
  assert.equal(errorMessage({detail:[{input:'secret'}]}, 'Erreur'), 'Erreur');
});
