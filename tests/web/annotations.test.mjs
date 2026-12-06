import test from 'node:test';
import assert from 'node:assert/strict';
import { annotationSegments, sortedIssues } from '../../apps/server/sillage_server/web/annotations.mjs';

const issue = (id, start, length, original) => ({ id, start, length, ...(original === undefined ? {} : { original }) });
const reconstruct = (segments) => segments.map((segment) => segment.text).join('');

test('plain text is preserved without annotations or normalization', () => {
  const text = '😀 Café\r\n  e\u0301té\n<script>alert(1)</script>\t';
  assert.deepEqual(annotationSegments(text, []), [{ start: 0, end: text.length, text, issueIDs: [] }]);
  assert.equal(reconstruct(annotationSegments(text, null)), text);
  assert.deepEqual(annotationSegments('', []), []);
});

test('annotations use UTF-16 and exact source citations after emoji', () => {
  const text = '😀 Les lettre.\r\n';
  const segments = annotationSegments(text, [issue('agreement', 7, 6, 'lettre')]);
  assert.deepEqual(segments, [
    { start: 0, end: 7, text: '😀 Les ', issueIDs: [] },
    { start: 7, end: 13, text: 'lettre', issueIDs: ['agreement'] },
    { start: 13, end: 16, text: '.\r\n', issueIDs: [] },
  ]);
  assert.equal(reconstruct(segments), text);
});

test('overlapping and nested ranges retain every concurrent issue', () => {
  const segments = annotationSegments('abcdefghij', [issue('inner', 3, 2), issue('right', 4, 5), issue('outer', 1, 6)]);
  assert.deepEqual(segments.map(({ text, issueIDs }) => [text, issueIDs]), [
    ['a', []], ['bc', ['outer']], ['d', ['outer', 'inner']],
    ['e', ['outer', 'inner', 'right']], ['fg', ['outer', 'right']], ['hi', ['right']], ['j', []],
  ]);
  assert.equal(reconstruct(segments), 'abcdefghij');
});

test('identical ranges preserve engine order and adjacent annotations do not overlap', () => {
  const segments = annotationSegments('abcdef', [issue('second', 0, 3), issue('first', 0, 3), issue('next', 3, 3)]);
  assert.deepEqual(segments.map(({ text, issueIDs }) => [text, issueIDs]), [
    ['abc', ['second', 'first']], ['def', ['next']],
  ]);
});

test('zero-length insertions at boundaries and inside a range have distinct markers', () => {
  const text = 'abcd';
  const segments = annotationSegments(text, [issue('end', 4, 0, ''), issue('whole', 0, 4, 'abcd'),
    issue('middle', 2, 0, ''), issue('start', 0, 0, ''), issue('also-middle', 2, 0)]);
  assert.deepEqual(segments, [
    { start: 0, end: 0, text: '', issueIDs: ['start'] },
    { start: 0, end: 2, text: 'ab', issueIDs: ['whole'] },
    { start: 2, end: 2, text: '', issueIDs: ['middle', 'also-middle'] },
    { start: 2, end: 4, text: 'cd', issueIDs: ['whole'] },
    { start: 4, end: 4, text: '', issueIDs: ['end'] },
  ]);
  assert.equal(reconstruct(segments), text);
  assert.deepEqual(annotationSegments('', [issue('empty-insertion', 0, 0, '')]), [
    { start: 0, end: 0, text: '', issueIDs: ['empty-insertion'] },
  ]);
});

test('invalid ranges, surrogate cuts, stale citations and invalid identifiers are omitted', () => {
  const text = '😀 e\u0301';
  const issues = [null, issue('negative', -1, 2), issue('long', 0, 100), issue('fraction', 2.5, 1),
    issue('surrogate-start', 1, 1), issue('surrogate-end', 0, 1), issue('stale', 3, 2, 'é'),
    issue('negative-length', 3, -1), issue('', 3, 2), issue(12, 3, 2), issue('good', 3, 2, 'e\u0301')];
  assert.deepEqual(sortedIssues(text, issues).map((item) => item.id), ['good']);
  assert.equal(reconstruct(annotationSegments(text, issues)), text);
});

test('an invalid duplicate cannot suppress a later valid citation; valid IDs stay unique', () => {
  const text = 'abcd';
  const issues = [issue('id', 0, 1, 'wrong'), issue('id', 0, 1, 'a'), issue('id', 3, 1, 'd')];
  assert.deepEqual(sortedIssues(text, issues), [issues[1]]);
  assert.deepEqual(annotationSegments(text, issues).map(({ text, issueIDs }) => [text, issueIDs]), [['a', ['id']], ['bcd', []]]);
});

test('literal HTML and special whitespace remain source data', () => {
  const text = '<img src=x onerror=alert(1)>\n\t&bonjour\u00a0!';
  const segments = annotationSegments(text, [issue('html', 0, '<img src=x onerror=alert(1)>'.length), issue('space', text.length - 2, 1, '\u00a0')]);
  assert.equal(reconstruct(segments), text);
  assert.equal(segments[0].text, '<img src=x onerror=alert(1)>');
  assert.equal(segments[0].issueIDs[0], 'html');
});

test('large source with many adjacent ranges remains lossless', () => {
  const text = 'a'.repeat(200_000);
  const issues = Array.from({ length: 20_000 }, (_, i) => issue(String(i), i * 10, 3));
  const segments = annotationSegments(text, issues);
  assert.equal(reconstruct(segments), text);
  assert.equal(segments.length, 40_000);
  assert.equal(segments[segments.length - 2].issueIDs[0], '19999');
});
