import test from 'node:test';
import assert from 'node:assert/strict';
import { LocalHistory, HISTORY_LIMITS } from '../../apps/server/sillage_server/web/local-history.mjs';

class Storage {
  constructor() { this.values = new Map(); this.fail = false; }
  getItem(key) { return this.values.get(key) ?? null; }
  setItem(key, value) { if (this.fail) throw new Error('QuotaExceededError'); this.values.set(key, value); }
  removeItem(key) { if (this.fail) throw new Error('SecurityError'); this.values.delete(key); }
}
const setup = () => { const storage = new Storage(), warnings = []; return { storage, warnings, history: new LocalHistory({ storage, onError: (message) => warnings.push(message) }) }; };

test('documents, options, Unicode and current draft survive reload without credentials or analysis', () => {
  const { history, storage } = setup();
  const options = { reform1990: true, ignoredWords: ['Sillage'], ignoredRules: ['RULE'], token: 'PRIVATE_TOKEN', engine: { available: true } };
  const document = history.create({ title: 'Été', text: '😀 e\u0301té', options, token: 'OTHER_SECRET' });
  history.saveDraft(document.id, { text: '😀 Café. Les chats.', title: 'Brouillon', issues: [{ text: 'LEAK' }], options });
  const restored = new LocalHistory({ storage }).current();
  assert.equal(restored.text, '😀 Café. Les chats.');
  assert.equal(restored.title, 'Brouillon');
  assert.equal(restored.options.reform1990, true);
  assert.deepEqual(restored.options.ignoredWords, ['Sillage']);
  assert.equal(restored.options.token, undefined);
  const payload = storage.getItem('sillage.history.v1');
  assert.ok(!payload.includes('PRIVATE_TOKEN') && !payload.includes('OTHER_SECRET') && !payload.includes('LEAK'));
});

test('returned snapshots cannot mutate stored state', () => {
  const { history } = setup();
  const document = history.create({ text: 'Initial', options: { ignoredWords: ['initial'] } });
  document.text = 'Mutated'; document.options.ignoredWords.push('mutated');
  const items = history.list(); items[0].versions[0].text = 'Changed';
  assert.equal(history.current().text, 'Initial');
  assert.deepEqual(history.current().options.ignoredWords, ['initial']);
  assert.equal(history.current().versions[0].text, 'Initial');
});

test('checkpoints deduplicate unchanged content and preserve old/new correction versions', () => {
  const { history } = setup();
  const document = history.create({ text: 'Les chat.' });
  history.checkpoint(document.id, { text: 'Les chat.', label: 'Analyse' });
  assert.equal(history.current().versions.length, 1);
  history.checkpoint(document.id, { text: 'Les chats.', label: 'Correction' });
  assert.deepEqual(history.current().versions.map((version) => version.text), ['Les chat.', 'Les chats.']);
  assert.equal(history.current().text, 'Les chats.');
});

test('restoration preserves the current unfinished draft before restoring an older version', () => {
  const { history } = setup();
  const document = history.create({ text: 'Original' });
  const initial = document.versions[0].id;
  history.saveDraft(document.id, { text: 'Brouillon non analysé' });
  history.restore(document.id, initial);
  const restored = history.current();
  assert.equal(restored.text, 'Original');
  assert.ok(restored.versions.some((version) => version.text === 'Brouillon non analysé' && version.label === 'Avant restauration'));
  assert.equal(restored.versions.at(-1).label, 'Version restaurée');
});

test('activation, removal and clear survive reload', () => {
  const { history, storage } = setup();
  const first = history.create({ title: 'Premier', text: 'Un' }), second = history.create({ title: 'Deuxième', text: 'Deux' });
  history.activate(first.id);
  assert.equal(new LocalHistory({ storage }).current().id, first.id);
  history.remove(first.id);
  assert.equal(history.get(first.id), null);
  assert.equal(new LocalHistory({ storage }).current().id, second.id);
  history.clear();
  assert.deepEqual(history.list(), []);
  assert.equal(new LocalHistory({ storage }).current(), null);
});

test('disabled history persists only its setting and never new text, including after reload', () => {
  const { history, storage } = setup();
  const original = history.create({ text: 'Public' });
  history.setEnabled(false);
  history.saveDraft(original.id, { text: 'PRIVATE_DRAFT' });
  history.create({ text: 'PRIVATE_NEW_DOCUMENT' });
  assert.equal(history.flush(), false);
  assert.ok(!storage.getItem('sillage.history.v1').includes('PRIVATE'));
  const reloaded = new LocalHistory({ storage });
  assert.equal(reloaded.isEnabled(), false);
  assert.equal(reloaded.current().text, 'Public');
  history.setEnabled(true);
  assert.ok(!storage.getItem('sillage.history.v1').includes('PRIVATE'));
});

test('explicit deletion still removes stored documents while history is disabled', () => {
  const { history, storage } = setup();
  const one = history.create({ text: 'Un' }), two = history.create({ text: 'Deux' });
  history.setEnabled(false);
  history.saveDraft(two.id, { text: 'PRIVATE_EDIT' });
  history.remove(one.id);
  const stored = new LocalHistory({ storage });
  assert.equal(stored.get(one.id), null);
  assert.equal(stored.get(two.id).text, 'Deux');
  assert.ok(!storage.getItem('sillage.history.v1').includes('PRIVATE_EDIT'));
  history.clear();
  assert.equal(storage.getItem('sillage.history.v1'), null);
});

test('corrupt or incompatible storage recovers safely and keeps valid partial entries', () => {
  const storage = new Storage(), warnings = [];
  storage.setItem('sillage.history.v1', '{ broken');
  const history = new LocalHistory({ storage, onError: (message) => warnings.push(message) });
  assert.deepEqual(history.list(), []);
  assert.equal(warnings.length, 1);
  const document = history.create({ text: 'Retenu' });
  const raw = JSON.parse(storage.getItem('sillage.history.v1')); raw.documents.push({ text: 'Invalid' });
  storage.setItem('sillage.history.v1', JSON.stringify(raw));
  const recovered = new LocalHistory({ storage });
  assert.equal(recovered.list().length, 1);
  assert.equal(recovered.current().id, document.id);
  storage.setItem('sillage.history.v1', JSON.stringify({ schemaVersion: 9, documents: [] }));
  assert.equal(new LocalHistory({ storage }).current(), null);
});

test('unavailable or quota-limited storage keeps drafts in memory without leaking their content', () => {
  const warnings = [];
  const history = new LocalHistory({ storage: null, onError: (message) => warnings.push(message) });
  const document = history.create({ text: 'PRIVATE_MEMORY' });
  history.saveDraft(document.id, { text: 'PRIVATE_MEMORY_UPDATED' });
  assert.equal(history.current().text, 'PRIVATE_MEMORY_UPDATED');
  assert.ok(warnings.length && !warnings.join().includes('PRIVATE_MEMORY'));
  const fixture = setup(); fixture.storage.fail = true;
  const draft = fixture.history.create({ text: 'PRIVATE_QUOTA' });
  fixture.history.saveDraft(draft.id, { text: 'PRIVATE_QUOTA_UPDATE' });
  assert.equal(fixture.history.current().text, 'PRIVATE_QUOTA_UPDATE');
  assert.ok(fixture.warnings.length && !fixture.warnings.join().includes('PRIVATE_QUOTA'));
  fixture.storage.fail = false;
  assert.equal(fixture.history.flush(), true);
  assert.equal(new LocalHistory({ storage: fixture.storage }).current().text, 'PRIVATE_QUOTA_UPDATE');
});

test('a throwing localStorage getter is handled inside construction', () => {
  const old = Object.getOwnPropertyDescriptor(globalThis, 'localStorage');
  Object.defineProperty(globalThis, 'localStorage', { configurable: true, get() { throw new Error('SecurityError'); } });
  try {
    const history = new LocalHistory();
    history.create({ text: 'Encore disponible en mémoire' });
    assert.equal(history.current().text, 'Encore disponible en mémoire');
  } finally {
    if (old) Object.defineProperty(globalThis, 'localStorage', old);
    else delete globalThis.localStorage;
  }
});

test('retention bounds documents and snapshots and never truncates retained text', () => {
  const { history, warnings } = setup();
  for (let n = 0; n < 25; n += 1) history.create({ text: `Texte ${n}` });
  assert.equal(history.list().length, HISTORY_LIMITS.documents);
  assert.equal(history.current().text, 'Texte 24');
  const document = history.current();
  for (let n = 0; n < 15; n += 1) history.checkpoint(document.id, { text: `Version ${n}` });
  assert.equal(history.current().versions.length, HISTORY_LIMITS.versions);
  assert.equal(history.current().versions.at(-1).text, 'Version 14');
  assert.ok(warnings.length);
});

test('global storage budget removes old versions/documents before current complete draft', () => {
  const { history, storage, warnings } = setup();
  const full = 'é😀'.repeat(60_000);
  for (let n = 0; n < 10; n += 1) history.create({ text: `${n} ${full}` });
  assert.ok(storage.getItem('sillage.history.v1').length <= HISTORY_LIMITS.serializedCharacters);
  assert.equal(history.current().text, `9 ${full}`);
  assert.equal(new LocalHistory({ storage }).current().text, `9 ${full}`);
  assert.ok(warnings.length);
});

test('an individual oversized draft remains complete in memory and leaves last stored version intact', () => {
  const { history, storage, warnings } = setup();
  const document = history.create({ text: 'Avant' });
  const huge = 'a'.repeat(HISTORY_LIMITS.serializedCharacters + 1);
  history.saveDraft(document.id, { text: huge });
  assert.equal(history.current().text, huge);
  assert.equal(new LocalHistory({ storage }).current().text, 'Avant');
  assert.ok(warnings.some((message) => message.includes('dépasse la capacité')));
});

test('a stale tab cannot resurrect externally erased history or bypass private mode on pagehide', () => {
  const storage = new Storage(), warnings = [];
  const tabA = new LocalHistory({ storage });
  const document = tabA.create({ text: 'Archive partagée' });
  tabA.checkpoint(document.id, { text: 'Version récente' });
  const tabB = new LocalHistory({ storage, onError: (message) => warnings.push(message) });
  tabA.clear();
  tabA.setEnabled(false);
  // A delayed storage event is deliberately absent: flush must detect the race.
  tabB.saveDraft(document.id, { text: 'Brouillon privé dans le second onglet' });
  assert.equal(tabB.flush(), false);
  assert.equal(storage.getItem('sillage.history.v1'), null);
  assert.equal(storage.getItem('sillage.history.v1.enabled'), 'false');
  assert.equal(tabB.isEnabled(), false);
  assert.equal(tabB.current().id, document.id);
  assert.equal(tabB.current().text, 'Brouillon privé dans le second onglet');
  assert.deepEqual(tabB.current().versions, []);
  assert.equal(tabB.setEnabled(true), false);
  assert.equal(storage.getItem('sillage.history.v1.enabled'), 'false');
  assert.ok(warnings.some((message) => message.includes('autre onglet')));
  assert.ok(!warnings.join().includes('Brouillon privé'));
});

test('storage events suspend writes immediately and unrelated keys are ignored', () => {
  const storage = new Storage();
  const tabA = new LocalHistory({ storage });
  const document = tabA.create({ text: 'Premier' });
  const tabB = new LocalHistory({ storage });
  assert.equal(tabB.handleStorageChange('unrelated.preference'), false);
  tabA.setEnabled(false);
  assert.equal(tabB.handleStorageChange('sillage.history.v1.enabled'), true);
  assert.equal(tabB.isEnabled(), false);
  assert.equal(tabB.current().id, document.id);
  tabB.saveDraft(document.id, { text: 'Ne pas stocker' });
  assert.ok(!storage.getItem('sillage.history.v1').includes('Ne pas stocker'));
});

test('external modifications cannot be overwritten by a stale tab and reload restores normal persistence', () => {
  const storage = new Storage();
  const tabA = new LocalHistory({ storage });
  const document = tabA.create({ text: 'Initial' });
  const tabB = new LocalHistory({ storage });
  tabA.saveDraft(document.id, { text: 'Version fraîche du premier onglet' });
  const fresh = storage.getItem('sillage.history.v1');
  tabB.checkpoint(document.id, { text: 'Version périmée du second onglet' });
  assert.equal(tabB.isEnabled(), false);
  assert.equal(tabB.setEnabled(true), false);
  assert.equal(storage.getItem('sillage.history.v1'), fresh);
  assert.equal(tabB.current().text, 'Version périmée du second onglet');
  const reloaded = new LocalHistory({ storage });
  assert.equal(reloaded.isEnabled(), true);
  assert.equal(reloaded.current().text, 'Version fraîche du premier onglet');
  reloaded.saveDraft(document.id, { text: 'Après rechargement' });
  assert.equal(new LocalHistory({ storage }).current().text, 'Après rechargement');
});

test('external clear drops obsolete archives but keeps the active complete draft and its ID', () => {
  const storage = new Storage();
  const tabA = new LocalHistory({ storage });
  tabA.create({ text: 'Ancien document' });
  const active = tabA.create({ text: 'Édition active 😀' });
  const tabB = new LocalHistory({ storage });
  tabA.clear();
  assert.equal(tabB.handleStorageChange(null), true);
  assert.equal(tabB.list().length, 1);
  assert.equal(tabB.current().id, active.id);
  assert.equal(tabB.current().text, 'Édition active 😀');
  assert.deepEqual(tabB.current().versions, []);
  assert.equal(tabB.flush(), false);
  assert.equal(storage.getItem('sillage.history.v1'), null);
});

test('explicit removal from a conflicted tab edits only fresh stored archives, never its private draft', () => {
  const storage = new Storage();
  const tabA = new LocalHistory({ storage });
  const first = tabA.create({ text: 'Supprimer explicitement' });
  const second = tabA.create({ text: 'Second document' });
  const tabB = new LocalHistory({ storage });
  tabA.saveDraft(second.id, { text: 'Second document actualisé' });
  tabB.saveDraft(second.id, { text: 'Brouillon privé périmé' });
  assert.equal(tabB.isEnabled(), false);
  tabB.remove(first.id);
  const restored = new LocalHistory({ storage });
  assert.equal(restored.get(first.id), null);
  assert.equal(restored.get(second.id).text, 'Second document actualisé');
  assert.ok(!storage.getItem('sillage.history.v1').includes('Brouillon privé périmé'));
  assert.equal(tabB.isEnabled(), false);
});

test('failed clear reports failure, preserves archives for retry and never claims persistent deletion', () => {
  const { history, storage, warnings } = setup();
  const original = history.create({ title: 'À effacer', text: 'PRIVATE_DELETE_MARKER' });
  const before = storage.getItem('sillage.history.v1');
  storage.fail = true;
  const failed = history.clear();
  assert.equal(failed.ok, false);
  assert.equal(failed.persisted, false);
  assert.equal(history.current().id, original.id);
  assert.equal(history.current().text, 'PRIVATE_DELETE_MARKER');
  assert.equal(storage.getItem('sillage.history.v1'), before);
  assert.ok(warnings.at(-1).includes('n’a pas pu être effacé'));
  assert.ok(!warnings.join().includes('PRIVATE_DELETE_MARKER'));
  storage.fail = false;
  assert.deepEqual(history.clear(), { ok: true, persisted: true, current: null });
  assert.equal(storage.getItem('sillage.history.v1'), null);
});

test('failed individual removal retains the document and can be retried without publishing a private draft', () => {
  const { history, storage } = setup();
  const first = history.create({ text: 'Archive à supprimer' });
  const active = history.create({ text: 'Archive conservée' });
  history.setEnabled(false);
  history.saveDraft(active.id, { text: 'PRIVATE_UNSAVED_DRAFT' });
  const before = storage.getItem('sillage.history.v1');
  storage.fail = true;
  assert.equal(history.remove(first.id).ok, false);
  assert.equal(history.get(first.id).text, 'Archive à supprimer');
  assert.equal(storage.getItem('sillage.history.v1'), before);
  storage.fail = false;
  const removed = history.remove(first.id);
  assert.equal(removed.ok, true);
  assert.equal(removed.persisted, true);
  assert.equal(removed.current.id, active.id);
  assert.equal(history.current().text, 'PRIVATE_UNSAVED_DRAFT');
  assert.equal(new LocalHistory({ storage }).current().text, 'Archive conservée');
});

test('unavailable storage does not promise deletion and keeps the complete draft', () => {
  const history = new LocalHistory({ storage: null });
  const draft = history.create({ text: 'Mémoire seulement 😀' });
  assert.equal(history.remove(draft.id).ok, false);
  assert.equal(history.clear().ok, false);
  assert.equal(history.current().text, 'Mémoire seulement 😀');
});

test('private-mode setting reports whether it was persisted independently from its in-memory state', () => {
  const { history, storage } = setup();
  history.create({ text: 'Avant le mode privé' });
  storage.fail = true;
  assert.equal(history.setEnabled(false), false);
  assert.equal(history.isEnabled(), false);
  assert.equal(new LocalHistory({ storage }).isEnabled(), true);
  storage.fail = false;
  assert.equal(history.setEnabled(false), true);
  assert.equal(new LocalHistory({ storage }).isEnabled(), false);
  assert.equal(history.setEnabled(true), true);
  assert.equal(history.isEnabled(), true);
});
