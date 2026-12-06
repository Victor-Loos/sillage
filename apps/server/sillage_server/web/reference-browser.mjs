import { safeExternalURL } from './review-utils.mjs';

export function normalizeReference(value) {
  return String(value || '').normalize('NFD').replace(/\p{M}/gu, '').toLocaleLowerCase('fr').replace(/[’']/gu, ' ').trim();
}
export function filterGuideArticles(articles, query = '', category = '') {
  const terms = normalizeReference(query).split(/\s+/u).filter(Boolean);
  return articles.filter((article) => (!category || article.category === category) && terms.every((term) =>
    normalizeReference([article.title, article.summary, article.body, ...(article.examples || [])].join(' ')).includes(term)));
}
export function groupConjugationTables(tables) {
  const groups = new Map();
  for (const table of tables || []) {
    const mood = table.mood || 'Autres formes';
    if (!groups.has(mood)) groups.set(mood, []);
    groups.get(mood).push(table);
  }
  return groups;
}

function node(tag, className = '', text) {
  const result = document.createElement(tag);
  if (className) result.className = className;
  if (text !== undefined) result.textContent = text;
  return result;
}
function button(label, className = '') {
  const result = node('button', className, label); result.type = 'button'; return result;
}
function clearAndAppend(target, ...children) { target.replaceChildren(...children); }
function empty(title, explanation) {
  const result = node('div', 'ref-empty'); result.append(node('h3', '', title), node('p', '', explanation)); return result;
}
function status(message, error = false) {
  const result = node('p', `ref-status${error ? ' ref-error' : ''}`, message); result.setAttribute('role', error ? 'alert' : 'status'); return result;
}
function section(title, content) {
  const result = node('section', 'ref-section'); result.append(node('h3', '', title), content); return result;
}
function sourceNote(entry) {
  const note = node('p', 'ref-source'); const url = safeExternalURL(entry.sourceURL);
  if (url) {
    const link = node('a', '', entry.source || 'Consulter la source'); link.href = url; link.target = '_blank'; link.rel = 'noopener noreferrer'; note.append(link);
  } else if (entry.source) note.append(document.createTextNode(entry.source));
  if (entry.license) note.append(document.createTextNode(`${note.childNodes.length ? ' · ' : ''}${entry.license}`));
  return note;
}
function labeledInput(id, placeholder, labelText) {
  const label = node('label', 'ref-field'); label.htmlFor = id; label.append(node('span', 'ref-field-label', labelText));
  const input = node('input', 'ref-input'); input.id = id; input.type = 'search'; input.maxLength = 256; input.placeholder = placeholder; label.append(input); return { label, input };
}
function setCurrent(item, selected) {
  item.classList.toggle('ref-current', selected);
  if (selected) item.setAttribute('aria-current', 'true'); else item.removeAttribute('aria-current');
}
function keyboardList(list) {
  list.addEventListener('keydown', (event) => {
    if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return;
    const buttons = [...list.querySelectorAll('button.ref-list-item')], current = buttons.indexOf(document.activeElement);
    if (!buttons.length) return;
    const index = event.key === 'Home' ? 0 : event.key === 'End' ? buttons.length - 1 :
      event.key === 'ArrowDown' ? Math.min(buttons.length - 1, current + 1) : Math.max(0, current - 1);
    event.preventDefault(); buttons[index].focus(); buttons[index].click();
  });
}
function mountPane(root, title, description, searchForm) {
  const heading = node('div', 'ref-heading'); heading.append(node('h1', '', title), node('p', '', description));
  const layout = node('div', 'ref-layout'), sidebar = node('aside', 'ref-sidebar'), reader = node('article', 'ref-reader');
  sidebar.setAttribute('aria-label', `${title} : résultats`); reader.setAttribute('aria-label', `${title} : article`); reader.tabIndex = -1;
  const back = button('‹ Revenir à la liste', 'ref-back'); back.addEventListener('click', () => { layout.classList.remove('ref-reading'); sidebar.querySelector('input,button,select')?.focus(); });
  const readingContent = node('div', 'ref-reading-content'); reader.append(back, readingContent); layout.append(sidebar, reader); root.replaceChildren(heading, searchForm, layout);
  return { root, layout, sidebar, reader, readingContent, back };
}

export function mountReferenceBrowser({ dictionaryRoot, guidesRoot, request, notify = () => {} }) {
  let dictionaryController = null, dictionaryEpoch = 0, guideController = null, guideEpoch = 0;
  let currentEntries = [], currentNearby = [], selectedEntry = null, selectedView = 'definitions';
  let conjugation = null, conjugationMood = '', conjugationTableIndex = 0, searchedWord = '';
  let guideArticles = null, selectedGuideID = null;

  const dictForm = node('form', 'ref-search-form');
  const { label: dictLabel, input: dictInput } = labeledInput('ref-dictionary-word', 'Un mot, un verbe…', 'Mot à consulter'); dictInput.required = true;
  const dictModeLabel = node('label', 'ref-mode-label', 'Consulter');
  const dictMode = node('select', 'ref-select'); dictMode.id = 'ref-dictionary-mode'; dictMode.setAttribute('aria-label', 'Type de consultation');
  for (const [value, label] of [['definitions', 'Définitions'], ['conjugation', 'Conjugaison'], ['search', 'Chercher un mot']]) {
    const option = node('option', '', label); option.value = value; dictMode.append(option);
  }
  dictModeLabel.append(dictMode); const dictSubmit = node('button', 'ref-submit', 'Rechercher'); dictSubmit.type = 'submit'; dictForm.append(dictLabel, dictModeLabel, dictSubmit);
  const dict = mountPane(dictionaryRoot, 'Dictionnaire', 'Explorez un mot, choisissez sa notice et consultez ses usages.', dictForm);
  const dictList = node('div', 'ref-list'); keyboardList(dictList); dict.sidebar.append(dictList);
  clearAndAppend(dictList, status('Vos résultats apparaîtront ici.'));
  clearAndAppend(dict.readingContent, empty('Un mot à éclaircir ?', 'Recherchez une définition, un verbe ou le début d’un mot. Votre rédaction reste disponible dans Rédaction.'));

  const guidesForm = node('form', 'ref-search-form ref-guides-search');
  const { label: guideLabel, input: guideInput } = labeledInput('ref-guide-query', 'Accords, ponctuation, clarté…', 'Rechercher un guide');
  const categoryLabel = node('label', 'ref-mode-label', 'Rubrique'); const categorySelect = node('select', 'ref-select'); categorySelect.id = 'ref-guide-category'; categorySelect.setAttribute('aria-label', 'Rubrique des guides'); categoryLabel.append(categorySelect);
  const allCategories = node('option', '', 'Toutes les rubriques'); allCategories.value = ''; categorySelect.append(allCategories);
  const guidesSubmit = node('button', 'ref-submit', 'Rechercher'); guidesSubmit.type = 'submit'; guidesForm.append(guideLabel, categoryLabel, guidesSubmit);
  const guides = mountPane(guidesRoot, 'Guides de langue', 'Un catalogue pour chercher, un article pour comprendre.', guidesForm);
  const guideCount = node('p', 'ref-list-heading'), guideList = node('div', 'ref-list'); keyboardList(guideList); guides.sidebar.append(guideCount, guideList);
  clearAndAppend(guideList, status('Le catalogue sera chargé à l’ouverture des guides.'));
  clearAndAppend(guides.readingContent, empty('Comprendre une règle', 'Choisissez un article dans le catalogue pour lire ses explications et ses exemples.'));

  function openReader(pane, focus = false) {
    pane.layout.classList.add('ref-reading'); pane.reader.scrollTop = 0;
    if (focus) pane.reader.focus({ preventScroll: true });
  }
  function cancelDictionaryRequest() {
    dictionaryController?.abort();
    dictionaryController = null;
    dictionaryEpoch += 1;
    dict.reader.setAttribute('aria-busy', 'false');
    dict.sidebar.setAttribute('aria-busy', 'false');
  }
  function selectEntryView(entry, view = 'definitions', focus = false) {
    // Selecting a local view supersedes an older fetch just as a new query does.
    cancelDictionaryRequest();
    selectedEntry = entry; selectedView = view; dictMode.value = 'definitions';
    dictionaryNotices(); renderEntry(); openReader(dict, focus);
  }
  function dictionaryNotices() {
    dictList.replaceChildren();
    if (currentEntries.length) {
      dictList.append(node('p', 'ref-list-heading', `${currentEntries.length} ${currentEntries.length > 1 ? 'notices' : 'notice'} pour « ${searchedWord} »`));
      for (const [index, entry] of currentEntries.entries()) {
        const choice = button('', 'ref-list-item');
        choice.append(node('strong', '', entry.word || searchedWord), node('span', 'ref-list-description', [entry.partOfSpeech, entry.gender].filter(Boolean).join(' · ') || `Notice ${index + 1}`));
        if (entry.definitions?.[0]) choice.append(node('span', 'ref-list-preview', entry.definitions[0]));
        setCurrent(choice, selectedEntry === entry);
        choice.addEventListener('click', () => selectEntryView(entry, 'definitions', true)); dictList.append(choice);
      }
    }
    const nearby = currentNearby.filter((word) => !currentEntries.some((entry) => normalizeReference(entry.word) === normalizeReference(word)));
    if (nearby.length) {
      dictList.append(node('p', 'ref-list-heading', currentEntries.length ? 'Mots proches' : 'Mots correspondants'));
      for (const word of nearby) {
        const choice = button(word, 'ref-list-item ref-word-choice'); choice.addEventListener('click', () => consultWord(word)); dictList.append(choice);
      }
    }
    if (!currentEntries.length && !nearby.length) dictList.append(status('Aucun mot trouvé dans le corpus disponible.'));
  }
  function wordLinks(words) {
    const result = node('div', 'ref-word-links');
    for (const word of words) {
      const link = button(word, 'ref-word-link'); link.addEventListener('click', () => consultWord(word)); result.append(link);
    }
    return result;
  }
  function renderEntry() {
    const entry = selectedEntry; if (!entry) return;
    const heading = node('div', 'ref-article-heading'); heading.append(node('h2', 'ref-word', entry.word || searchedWord));
    if (entry.partOfSpeech || entry.gender || entry.pronunciation) heading.append(node('p', 'ref-entry-meta', [entry.partOfSpeech, entry.gender, entry.pronunciation].filter(Boolean).join(' · ')));
    const tabs = node('div', 'ref-article-tabs'); tabs.setAttribute('role', 'tablist'); tabs.setAttribute('aria-label', 'Rubriques de la notice');
    const views = [['definitions', 'Définitions'], ['relations', 'Mots liés'], ['etymology', 'Étymologie']];
    if (/verb|verbe/iu.test(entry.partOfSpeech || '')) views.push(['conjugation', 'Conjugaison']);
    const content = node('div', 'ref-entry-content'); content.setAttribute('role', 'tabpanel'); content.id = 'ref-entry-content';
    for (const [view, label] of views) {
      const tab = button(label, 'ref-article-tab'); tab.id = `ref-entry-tab-${view}`; tab.setAttribute('role', 'tab'); tab.setAttribute('aria-selected', String(view === selectedView)); tab.setAttribute('aria-controls', content.id); tab.tabIndex = view === selectedView ? 0 : -1;
      tab.addEventListener('click', () => { if (view === 'conjugation') { fetchConjugation(entry.word || searchedWord); return; } selectEntryView(entry, view); document.getElementById(`ref-entry-tab-${view}`)?.focus({ preventScroll: true }); }); tabs.append(tab);
    }
    tabs.addEventListener('keydown', (event) => {
      const items = [...tabs.querySelectorAll('button')], index = items.indexOf(document.activeElement);
      if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return;
      const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1 : (index + (event.key === 'ArrowRight' ? 1 : items.length - 1)) % items.length;
      event.preventDefault(); items[next].click();
    });
    content.setAttribute('aria-labelledby', `ref-entry-tab-${selectedView}`);
    if (selectedView === 'definitions') {
      if (entry.definitions?.length) {
        const list = node('ol', 'ref-definitions'); for (const definition of entry.definitions) list.append(node('li', '', definition)); content.append(list);
      } else content.append(status('Cette notice ne contient pas de définition.'));
      if (entry.examples?.length) {
        const examples = node('div', 'ref-examples'); for (const example of entry.examples.slice(0, 5)) examples.append(node('blockquote', '', example)); content.append(section('Exemples d’usage', examples));
        if (entry.examples.length > 5) {
          const more = node('details', 'ref-more'); more.append(node('summary', '', `${entry.examples.length - 5} autres exemples`));
          for (const example of entry.examples.slice(5)) more.append(node('blockquote', 'ref-extra-example', example)); content.append(more);
        }
      }
      if (entry.forms?.length) {
        const forms = node('details', 'ref-more'); forms.append(node('summary', '', 'Formes attestées'));
        for (const form of entry.forms.slice(0, 50)) forms.append(node('p', '', [form.form, ...(form.tags || [])].filter(Boolean).join(' · '))); content.append(forms);
      }
    } else if (selectedView === 'relations') {
      let found = false;
      for (const [key, label] of [['synonyms', 'Synonymes'], ['antonyms', 'Antonymes'], ['related', 'Mots liés']]) {
        if (entry[key]?.length) { content.append(section(label, wordLinks(entry[key]))); found = true; }
      }
      if (!found) content.append(status('Aucun synonyme, antonyme ou mot lié n’est renseigné dans cette notice.'));
    } else if (selectedView === 'etymology') {
      content.append(entry.etymology ? node('div', 'ref-prose', entry.etymology) : status('L’étymologie n’est pas renseignée dans cette notice.'));
    }
    clearAndAppend(dict.readingContent, heading, tabs, content, sourceNote(entry));
  }
  function renderConjugation() {
    if (!conjugation) return;
    const groups = groupConjugationTables(conjugation.tables), moods = [...groups.keys()];
    if (!moods.includes(conjugationMood)) conjugationMood = moods[0] || '';
    const tables = groups.get(conjugationMood) || []; conjugationTableIndex = Math.max(0, Math.min(conjugationTableIndex, tables.length - 1));
    dictList.replaceChildren(node('p', 'ref-list-heading', 'Modes et temps'));
    const moodLabel = node('label', 'ref-side-field', 'Mode'); const moodSelect = node('select', 'ref-select'); moodSelect.setAttribute('aria-label', 'Mode de conjugaison');
    for (const mood of moods) { const option = node('option', '', mood); option.value = mood; moodSelect.append(option); } moodSelect.value = conjugationMood;
    moodSelect.addEventListener('change', () => { conjugationMood = moodSelect.value; conjugationTableIndex = 0; renderConjugation(); dictList.querySelector('select')?.focus({ preventScroll: true }); }); moodLabel.append(moodSelect); dictList.append(moodLabel);
    for (const [index, table] of tables.entries()) {
      const choice = button(table.tense || 'Formes', 'ref-list-item'); setCurrent(choice, conjugationTableIndex === index); choice.addEventListener('click', () => { conjugationTableIndex = index; renderConjugation(); openReader(dict, true); }); dictList.append(choice);
    }
    if (selectedEntry) { const back = button('Revenir à la définition', 'ref-inline-action'); back.addEventListener('click', () => selectEntryView(selectedEntry)); dictList.append(back); }
    const heading = node('div', 'ref-article-heading'); heading.append(node('h2', 'ref-word', conjugation.verb || searchedWord), node('p', 'ref-entry-meta', 'Conjugaison'));
    const table = tables[conjugationTableIndex];
    const content = node('div', 'ref-entry-content');
    if (table) {
      content.append(node('h3', 'ref-tense-title', [table.mood, table.tense].filter(Boolean).join(' : ')));
      const rows = node('table', 'ref-conjugation-table'); const body = node('tbody');
      for (const form of table.forms || []) { const row = node('tr'); const pronoun = node('th', '', form.pronoun); pronoun.scope = 'row'; row.append(pronoun, node('td', '', form.form)); body.append(row); } rows.append(body); content.append(rows);
    } else content.append(status('Aucune forme disponible pour ce verbe. Vérifiez son infinitif.'));
    clearAndAppend(dict.readingContent, heading, content, sourceNote(conjugation));
  }
  async function fetchConjugation(word) {
    dictionaryController?.abort(); const controller = new AbortController(); dictionaryController = controller; const epoch = ++dictionaryEpoch;
    if (selectedEntry && normalizeReference(selectedEntry.word) !== normalizeReference(word)) { selectedEntry = null; currentEntries = []; currentNearby = []; }
    dictInput.value = word; searchedWord = word; dictMode.value = 'conjugation';
    clearAndAppend(dict.readingContent, status(`Consultation de la conjugaison de « ${word} »…`)); openReader(dict); dict.reader.setAttribute('aria-busy', 'true');
    try {
      const result = await request(`conjugate?verb=${encodeURIComponent(word)}`, { signal: controller.signal });
      if (epoch !== dictionaryEpoch || controller.signal.aborted) return;
      conjugation = result; conjugationMood = ''; conjugationTableIndex = 0; renderConjugation(); openReader(dict);
    } catch (error) {
      if (error.name !== 'AbortError' && epoch === dictionaryEpoch) {
        const feedback = empty('Conjugaison indisponible', error.message); feedback.setAttribute('role', 'alert');
        clearAndAppend(dict.readingContent, feedback); openReader(dict);
      }
    } finally { if (epoch === dictionaryEpoch) { dictionaryController = null; dict.reader.setAttribute('aria-busy', 'false'); } }
  }
  async function consultWord(word, mode = 'definitions') {
    word = String(word || '').trim(); if (!word) return;
    if (mode === 'conjugation') return fetchConjugation(word);
    dictionaryController?.abort(); const controller = new AbortController(); dictionaryController = controller; const epoch = ++dictionaryEpoch;
    dictInput.value = word; searchedWord = word; dictMode.value = mode;
    currentEntries = []; currentNearby = []; selectedEntry = null; conjugation = null;
    clearAndAppend(dictList, status('Recherche dans le corpus…')); clearAndAppend(dict.readingContent, status(`Recherche de « ${word} »…`)); dict.reader.setAttribute('aria-busy', 'true');
    try {
      const operations = mode === 'search' ? [Promise.resolve(null), request(`search?query=${encodeURIComponent(word)}&mode=prefix&limit=40`, { signal: controller.signal })] :
        [request(`lookup?word=${encodeURIComponent(word)}`, { signal: controller.signal }), request(`search?query=${encodeURIComponent(word)}&mode=prefix&limit=20`, { signal: controller.signal })];
      const [looked, nearby] = await Promise.allSettled(operations);
      if (epoch !== dictionaryEpoch || controller.signal.aborted) return;
      if (mode === 'search' && nearby.status === 'rejected') throw nearby.reason;
      if (looked.status === 'rejected' && nearby.status === 'rejected') throw looked.reason;
      currentEntries = looked.status === 'fulfilled' ? looked.value?.entries || [] : [];
      currentNearby = nearby.status === 'fulfilled' ? nearby.value?.words || [] : [];
      if (mode !== 'search' && looked.status === 'rejected') {
        notify('Les définitions sont indisponibles ; les mots correspondants restent consultables.', true);
      }
      selectedEntry = currentEntries[0] || null; selectedView = 'definitions'; dictionaryNotices();
      if (selectedEntry) { renderEntry(); openReader(dict); }
      else if (mode === 'search' && currentNearby.length) {
        clearAndAppend(dict.readingContent, empty('Choisissez un mot', 'Les mots commençant par votre recherche se trouvent dans la liste. Sélectionnez-en un pour lire sa définition.')); dict.layout.classList.remove('ref-reading');
      } else {
        clearAndAppend(dict.readingContent, empty('Aucune notice pour ce mot', 'Vérifiez l’orthographe ou choisissez un mot proche. Le dictionnaire ne crée pas de définition pour les mots absents du corpus.')); dict.layout.classList.remove('ref-reading');
      }
    } catch (error) {
      if (error.name !== 'AbortError' && epoch === dictionaryEpoch) {
        clearAndAppend(dictList, status('Corpus lexical indisponible.', true)); clearAndAppend(dict.readingContent, empty('Le dictionnaire est indisponible', error.message)); openReader(dict);
      }
    } finally { if (epoch === dictionaryEpoch) { dictionaryController = null; dict.reader.setAttribute('aria-busy', 'false'); } }
  }
  dictMode.addEventListener('change', () => {
    const pending = Boolean(dictionaryController);
    cancelDictionaryRequest();
    if (selectedEntry) { selectedView = 'definitions'; renderEntry(); openReader(dict); }
    else if (pending) {
      clearAndAppend(dictList, status('Lancez une recherche avec le type de consultation choisi.'));
      clearAndAppend(dict.readingContent, empty('Choisissez un mot', 'La consultation précédente a été interrompue. Lancez votre nouvelle recherche.'));
      dict.layout.classList.remove('ref-reading');
    }
  });
  dictForm.addEventListener('submit', (event) => { event.preventDefault(); consultWord(dictInput.value, dictMode.value); });

  function renderGuideArticle(article) {
    selectedGuideID = article.id;
    const heading = node('div', 'ref-article-heading'); heading.append(node('p', 'ref-entry-meta', article.category || 'Guide'), node('h2', 'ref-guide-title', article.title));
    const content = node('div', 'ref-guide-content'); if (article.summary) content.append(node('p', 'ref-guide-summary', article.summary));
    for (const paragraph of String(article.body || '').split(/\n\s*\n/u)) if (paragraph.trim()) content.append(node('p', '', paragraph));
    if (article.examples?.length) {
      const examples = node('div', 'ref-examples'); for (const example of article.examples) examples.append(node('blockquote', '', example)); content.append(section('Exemples', examples));
    }
    content.append(node('p', 'ref-source', 'Guide original Sillage · CC BY-SA 4.0'));
    clearAndAppend(guides.readingContent, heading, content); openReader(guides);
    for (const choice of guideList.querySelectorAll('[data-guide-id]')) setCurrent(choice, choice.dataset.guideId === article.id);
  }
  function renderGuideList({ revealFirst = false } = {}) {
    if (!guideArticles) return;
    const filtered = filterGuideArticles(guideArticles, guideInput.value, categorySelect.value);
    guideCount.textContent = `${filtered.length} ${filtered.length > 1 ? 'guides' : 'guide'}`;
    guideList.replaceChildren();
    for (const article of filtered) {
      const choice = button('', 'ref-list-item'); choice.dataset.guideId = article.id; choice.append(node('strong', '', article.title), node('span', 'ref-list-description', article.category)); setCurrent(choice, selectedGuideID === article.id);
      choice.addEventListener('click', () => { renderGuideArticle(article); openReader(guides, true); }); guideList.append(choice);
    }
    if (!filtered.length) guideList.append(status('Aucun guide pour cette recherche. Essayez un autre terme ou une autre rubrique.'));
    if (revealFirst && filtered.length && !filtered.some((article) => article.id === selectedGuideID)) renderGuideArticle(filtered[0]);
    if (revealFirst && !filtered.length) {
      clearAndAppend(guides.readingContent, empty('Aucun guide correspondant', 'Modifiez votre recherche ou sélectionnez toutes les rubriques.')); guides.layout.classList.remove('ref-reading'); selectedGuideID = null;
    }
  }
  async function ensureGuides() {
    if (guideArticles) return true;
    // Concurrent opens and correction-linked requests share the same load.
    if (guideController && !guideController.signal.aborted) return guideController.loadPromise;
    const controller = new AbortController(); guideController = controller; const epoch = ++guideEpoch;
    clearAndAppend(guideList, status('Chargement du catalogue…')); guides.sidebar.setAttribute('aria-busy', 'true');
    controller.loadPromise = (async () => {
      try {
        const result = await request('guides', { signal: controller.signal });
        if (epoch !== guideEpoch || controller.signal.aborted) return false;
        guideArticles = result.articles || []; categorySelect.replaceChildren(allCategories);
        for (const category of [...new Set(guideArticles.map((article) => article.category).filter(Boolean))].sort((a, b) => a.localeCompare(b, 'fr'))) {
          const option = node('option', '', category); option.value = category; categorySelect.append(option);
        }
        renderGuideList();
        if (guideArticles.length) { renderGuideArticle(guideArticles[0]); guides.layout.classList.remove('ref-reading'); }
        else clearAndAppend(guides.readingContent, empty('Aucun guide disponible', 'Vérifiez les ressources du serveur.'));
        return true;
      } catch (error) {
        if (error.name !== 'AbortError' && epoch === guideEpoch) {
          clearAndAppend(guideList, status(error.message, true));
          const retry = button('Réessayer le chargement', 'ref-inline-action'); retry.addEventListener('click', () => ensureGuides()); guideList.append(retry);
        }
        return false;
      } finally { if (epoch === guideEpoch) { guideController = null; guides.sidebar.setAttribute('aria-busy', 'false'); } }
    })();
    return controller.loadPromise;
  }
  guidesForm.addEventListener('submit', async (event) => { event.preventDefault(); if (await ensureGuides()) { renderGuideList({ revealFirst: true }); if (selectedGuideID) openReader(guides); } });
  guideInput.addEventListener('input', () => { renderGuideList(); guides.layout.classList.remove('ref-reading'); });
  categorySelect.addEventListener('change', () => { renderGuideList({ revealFirst: true }); guides.layout.classList.remove('ref-reading'); });

  return {
    enter(tabName) { if (tabName === 'guides') return ensureGuides(); return Promise.resolve(true); },
    connectionChanged() {
      dictionaryController?.abort(); guideController?.abort(); dictionaryEpoch += 1; guideEpoch += 1; dictionaryController = null; guideController = null;
      currentEntries = []; currentNearby = []; selectedEntry = null; conjugation = null; searchedWord = ''; guideArticles = null; selectedGuideID = null;
      dictInput.value = ''; guideInput.value = ''; categorySelect.replaceChildren(allCategories); guideCount.textContent = '';
      for (const pane of [dict, guides]) { pane.layout.classList.remove('ref-reading'); pane.reader.removeAttribute('aria-busy'); pane.sidebar.removeAttribute('aria-busy'); }
      clearAndAppend(dictList, status('Nouvelle connexion : recherchez un mot.')); clearAndAppend(dict.readingContent, empty('Dictionnaire', 'Les prochaines consultations utiliseront votre nouvelle connexion.'));
      clearAndAppend(guideList, status('Ouvrez les guides pour charger le catalogue.')); clearAndAppend(guides.readingContent, empty('Guides de langue', 'Le catalogue sera chargé depuis la nouvelle connexion.'));
    },
    consultWord,
    async showGuide(id) {
      if (!await ensureGuides()) return;
      const article = guideArticles.find((item) => item.id === id);
      if (!article) { notify('Ce guide n’est pas disponible dans le catalogue du serveur.', true); return; }
      guideInput.value = ''; categorySelect.value = ''; renderGuideList(); renderGuideArticle(article); openReader(guides, true);
      guideList.querySelector(`[data-guide-id="${CSS.escape(article.id)}"]`)?.scrollIntoView({ block: 'nearest' });
    },
  };
}
