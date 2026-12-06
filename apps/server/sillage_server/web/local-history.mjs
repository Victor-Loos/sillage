/** Browser-only documents and revision snapshots. Never persist API credentials. */
export const HISTORY_LIMITS = Object.freeze({ documents: 20, versions: 10, serializedCharacters: 1_500_000 });
const clone = (value) => value === undefined ? undefined : JSON.parse(JSON.stringify(value));
let nextID = 0;
const id = () => globalThis.crypto?.randomUUID?.() || `local-${Date.now().toString(36)}-${(++nextID).toString(36)}-${Math.random().toString(36).slice(2)}`;
const now = () => new Date().toISOString();
const isRecord = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const validID = (value) => typeof value === 'string' && value.length > 0 && value.length <= 128;
const validDate = (value) => typeof value === 'string' && Number.isFinite(Date.parse(value));
const label = (value, fallback = '') => typeof value === 'string' ? value.trim().slice(0, 160) : fallback;

/** Deliberately whitelist only the public revision preferences, not arbitrary data. */
function safeOptions(value) {
  const result = { language: 'fr', reform1990: false, checkStyle: true, checkTypography: true, ignoredWords: [], ignoredRules: [] };
  if (!isRecord(value)) return result;
  for (const key of ['reform1990', 'checkStyle', 'checkTypography']) {
    if (typeof value[key] === 'boolean') result[key] = value[key];
  }
  for (const key of ['ignoredWords', 'ignoredRules']) {
    if (Array.isArray(value[key])) result[key] = [...new Set(value[key].filter((item) => typeof item === 'string' && item.length <= 256))].slice(0, 1000);
  }
  return result;
}
function sameContent(left, right) {
  return left.text === right.text && JSON.stringify(left.options) === JSON.stringify(right.options);
}
function snapshot(document, name) {
  return { id: id(), text: document.text, options: clone(document.options), label: label(name, 'Version enregistrée'), createdAt: now() };
}
function normalizeVersion(value) {
  if (!isRecord(value) || !validID(value.id) || typeof value.text !== 'string' || !validDate(value.createdAt)) return null;
  return { id: value.id, text: value.text, options: safeOptions(value.options), label: label(value.label, 'Version enregistrée'), createdAt: value.createdAt };
}
function normalizeDocument(value) {
  if (!isRecord(value) || !validID(value.id) || typeof value.text !== 'string' || !validDate(value.updatedAt) || !Array.isArray(value.versions)) return null;
  const versions = value.versions.map(normalizeVersion).filter(Boolean);
  const seen = new Set();
  return { id: value.id, title: label(value.title), text: value.text, options: safeOptions(value.options), updatedAt: value.updatedAt,
    versions: versions.filter((item) => !seen.has(item.id) && seen.add(item.id)).slice(-HISTORY_LIMITS.versions) };
}

export class LocalHistory {
  constructor(configuration = {}) {
    this.key = configuration.key || 'sillage.history.v1';
    this.onError = typeof configuration.onError === 'function' ? configuration.onError : () => {};
    this.documents = [];
    this.currentID = null;
    this.enabled = true;
    this.storage = null;
    this.lastWarning = '';
    this.conflicted = false;
    this.lastStoredValue = null;
    this.lastStoredEnabled = null;
    try {
      // Accessing localStorage itself can throw in private/restricted contexts.
      this.storage = Object.hasOwn(configuration, 'storage') ? configuration.storage : globalThis.localStorage;
      if (!this.storage || typeof this.storage.getItem !== 'function' || typeof this.storage.setItem !== 'function') throw new Error('unavailable');
      this.lastStoredEnabled = this.storage.getItem(`${this.key}.enabled`);
      this.enabled = this.lastStoredEnabled !== 'false';
      const raw = this.storage.getItem(this.key);
      this.lastStoredValue = raw;
      if (raw) this._load(raw);
    } catch {
      this.storage = null;
      this._warn('Le stockage du navigateur est indisponible. Votre travail reste dans cet onglet uniquement.');
    }
  }

  _warn(message) {
    if (message === this.lastWarning) return;
    this.lastWarning = message;
    try { this.onError(message); } catch { /* A UI callback must not discard a draft. */ }
  }

  _load(raw) {
    try {
      const data = JSON.parse(raw);
      if (!isRecord(data) || data.schemaVersion !== 1 || !Array.isArray(data.documents)) throw new Error('schema');
      const seen = new Set();
      this.documents = data.documents.map(normalizeDocument).filter((document) => document && !seen.has(document.id) && seen.add(document.id));
      this.currentID = this.documents.some((document) => document.id === data.currentID) ? data.currentID : this.documents[0]?.id || null;
      if (this.documents.length !== data.documents.length) this._warn('Certaines entrées de l’historique local étaient illisibles. Les autres ont été conservées.');
      this._retain();
    } catch {
      this.documents = [];
      this.currentID = null;
      this._warn('L’historique local est illisible. Vous pouvez commencer un nouveau texte.');
    }
  }

  _state() { return { schemaVersion: 1, currentID: this.currentID, documents: this.documents }; }

  _retain() {
    let removed = false;
    for (const document of this.documents) {
      if (document.versions.length > HISTORY_LIMITS.versions) { document.versions = document.versions.slice(-HISTORY_LIMITS.versions); removed = true; }
    }
    if (this.documents.length > HISTORY_LIMITS.documents) { this.documents = this.documents.slice(0, HISTORY_LIMITS.documents); removed = true; }
    let serialized = JSON.stringify(this._state());
    while (serialized.length > HISTORY_LIMITS.serializedCharacters) {
      // Delete oldest snapshots before deleting whole, least-recent documents.
      const owner = [...this.documents].reverse().find((document) => document.versions.length);
      if (owner) { owner.versions.shift(); removed = true; }
      else if (this.documents.length > 1) { this.documents.pop(); removed = true; }
      else {
        this._warn('Ce texte dépasse la capacité de l’historique local. Il reste intégralement dans cet onglet ; exportez-le pour le conserver.');
        return null;
      }
      serialized = JSON.stringify(this._state());
    }
    if (removed) this._warn('Les versions ou textes les plus anciens ont été retirés pour respecter la capacité de l’historique local.');
    return serialized;
  }

  _checkStorage() {
    if (this.conflicted) return false;
    if (!this.storage) return true; // Storage was unavailable: continue in memory.
    try {
      const raw = this.storage.getItem(this.key);
      const enabled = this.storage.getItem(`${this.key}.enabled`);
      if (raw === this.lastStoredValue && enabled === this.lastStoredEnabled) return true;
      this.conflicted = true;
      this.enabled = false;
      if (raw === null || enabled === 'false') {
        // Respect an external erase/private-mode choice. The active editor keeps
        // its identity and complete draft, but obsolete archives disappear.
        const active = this.documents.find((document) => document.id === this.currentID);
        if (active) active.versions = [];
        this.documents = active ? [active] : [];
      }
      this._warn('L’historique a changé dans un autre onglet. La sauvegarde est suspendue ici pour protéger vos textes. Votre brouillon reste dans cet onglet ; exportez-le puis rechargez la page.');
      return false;
    } catch {
      this._warn('Le stockage du navigateur ne peut plus être vérifié. La sauvegarde est suspendue ; votre brouillon reste dans cet onglet.');
      return false;
    }
  }

  /** Called by the UI for storage events; flush also checks before every write. */
  handleStorageChange(key) {
    if (key !== null && key !== this.key && key !== `${this.key}.enabled`) return false;
    this._checkStorage();
    return this.conflicted;
  }

  /** Retry a storage write after a browser quota/restriction changes. */
  flush() {
    if (!this._checkStorage() || !this.enabled) return false;
    const serialized = this._retain();
    if (!this.storage || serialized === null || !this._checkStorage()) return false;
    try {
      this.storage.setItem(this.key, serialized);
      this.lastStoredValue = serialized;
      this.lastWarning = '';
      return true;
    } catch {
      this._warn('L’historique n’a pas pu être enregistré dans ce navigateur. Votre travail est conservé dans cet onglet ; exportez-le avant de le fermer.');
      return false;
    }
  }

  list() { return clone(this.documents); }
  get(documentID) { return clone(this.documents.find((document) => document.id === documentID) || null); }
  current() { return this.get(this.currentID); }
  isEnabled() { return this.enabled && !this.conflicted; }

  _find(documentID) {
    const document = this.documents.find((item) => item.id === documentID);
    if (!document) throw new Error('Ce texte n’est plus disponible dans l’historique local.');
    return document;
  }

  _touch(document) {
    document.updatedAt = now();
    this.documents = [document, ...this.documents.filter((item) => item.id !== document.id)];
    this.currentID = document.id;
    // Apply fixed retention while storage is disabled too, but never write texts.
    this._retain();
    this.flush();
    return clone(document);
  }

  create({ title = '', text = '', options = {} } = {}) {
    if (typeof text !== 'string') throw new TypeError('Le brouillon doit être un texte.');
    const document = { id: id(), title: label(title), text, options: safeOptions(options), updatedAt: now(), versions: [] };
    if (text) document.versions.push(snapshot(document, 'Texte initial'));
    return this._touch(document);
  }

  activate(documentID) {
    const document = this._find(documentID);
    this.currentID = document.id;
    this.flush();
    return clone(document);
  }

  saveDraft(documentID, changes = {}) {
    const document = this._find(documentID);
    if (Object.hasOwn(changes, 'text')) {
      if (typeof changes.text !== 'string') throw new TypeError('Le brouillon doit être un texte.');
      document.text = changes.text;
    }
    if (Object.hasOwn(changes, 'title')) document.title = label(changes.title);
    if (Object.hasOwn(changes, 'options')) document.options = safeOptions(changes.options);
    return this._touch(document);
  }

  _checkpoint(document, name) {
    const previous = document.versions.at(-1);
    if (!previous || !sameContent(previous, document)) document.versions.push(snapshot(document, name));
  }

  checkpoint(documentID, changes = {}) {
    const document = this._find(documentID);
    const nextText = Object.hasOwn(changes, 'text') ? changes.text : document.text;
    if (typeof nextText !== 'string') throw new TypeError('Le brouillon doit être un texte.');
    const nextOptions = Object.hasOwn(changes, 'options') ? safeOptions(changes.options) : document.options;
    if (!sameContent(document, { text: nextText, options: nextOptions })) this._checkpoint(document, 'Avant modification');
    document.text = nextText;
    document.options = clone(nextOptions);
    this._checkpoint(document, changes.label || 'Version enregistrée');
    return this._touch(document);
  }

  restore(documentID, versionID) {
    const document = this._find(documentID);
    const version = document.versions.find((item) => item.id === versionID);
    if (!version) throw new Error('Cette version n’est plus disponible dans l’historique local.');
    const target = clone(version);
    this._checkpoint(document, 'Avant restauration');
    document.text = target.text;
    document.options = clone(target.options);
    this._checkpoint(document, 'Version restaurée');
    return this._touch(document);
  }

  /** Delete only the requested persisted archive, never a private draft. */
  remove(documentID) {
    this._checkStorage();
    if (!this.storage) {
      this._warn('La suppression ne peut pas être confirmée dans ce navigateur. Réessayez ou effacez les données du site.');
      return { ok: false, persisted: false, current: this.current() };
    }
    try {
      const raw = this.storage.getItem(this.key);
      let updated = raw;
      if (raw !== null) {
        const stored = JSON.parse(raw);
        if (!isRecord(stored) || !Array.isArray(stored.documents)) throw new Error('invalid history');
        stored.documents = stored.documents.filter((document) => document.id !== documentID);
        if (stored.currentID === documentID) stored.currentID = stored.documents[0]?.id || null;
        updated = JSON.stringify(stored);
        this.storage.setItem(this.key, updated);
      }
      // Read back before reporting success. A rejection must leave the in-memory
      // archive available so the user can retry or export it.
      if (this.storage.getItem(this.key) !== updated) throw new Error('unconfirmed deletion');
      this.lastStoredValue = updated;
      this.documents = this.documents.filter((document) => document.id !== documentID);
      if (this.currentID === documentID) this.currentID = this.documents[0]?.id || null;
      this.lastWarning = '';
      return { ok: true, persisted: true, current: this.current() };
    } catch {
      this._warn('Le texte n’a pas pu être supprimé de ce navigateur. Réessayez ou effacez les données du site.');
      return { ok: false, persisted: false, current: this.current() };
    }
  }

  /** Clear persisted history before discarding its in-memory representation. */
  clear() {
    this._checkStorage();
    if (!this.storage) {
      this._warn('L’effacement ne peut pas être confirmé dans ce navigateur. Réessayez ou effacez les données du site.');
      return { ok: false, persisted: false, current: this.current() };
    }
    try {
      this.storage.removeItem(this.key);
      if (this.storage.getItem(this.key) !== null) throw new Error('unconfirmed deletion');
      this.lastStoredValue = null;
      this.documents = [];
      this.currentID = null;
      this.lastWarning = '';
      return { ok: true, persisted: true, current: null };
    } catch {
      this._warn('L’historique n’a pas pu être effacé de ce navigateur. Réessayez ou effacez les données du site.');
      return { ok: false, persisted: false, current: this.current() };
    }
  }

  /** Set the in-memory choice; return whether that choice was persisted. */
  setEnabled(enabled) {
    if (typeof enabled !== 'boolean') throw new TypeError('Le réglage de l’historique doit être un booléen.');
    if (!this._checkStorage()) {
      if (this.conflicted && enabled) this._warn('L’historique reste suspendu dans cet onglet. Exportez votre brouillon puis rechargez la page avant de réactiver la sauvegarde.');
      return false;
    }
    this.enabled = enabled;
    if (!this.storage) {
      this._warn('Le choix de conservation de l’historique ne peut pas être enregistré dans ce navigateur.');
      return false;
    }
    try {
      const value = String(enabled);
      this.storage.setItem(`${this.key}.enabled`, value);
      if (this.storage.getItem(`${this.key}.enabled`) !== value) throw new Error('unconfirmed preference');
      this.lastStoredEnabled = value;
      this.lastWarning = '';
      // Enabling does not automatically publish drafts written in private mode.
      return true;
    } catch {
      this._warn('Le choix de conservation de l’historique ne peut pas être enregistré dans ce navigateur.');
      return false;
    }
  }
}
