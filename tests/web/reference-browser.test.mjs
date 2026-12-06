import test from 'node:test';
import assert from 'node:assert/strict';
import { normalizeReference, filterGuideArticles, groupConjugationTables } from '../../apps/server/sillage_server/web/reference-browser.mjs';

test('guide search matches accents, apostrophes and all terms without changing article data', () => {
  const articles = [{id:'a',title:'L’accord du participe',category:'Grammaire',summary:'Déjà relu',body:'Avec être et avoir.',examples:['Les lettres reçues.']}, {id:'b',title:'La virgule',category:'Typographie',body:'Une pause.'}];
  assert.equal(normalizeReference('L’ACCORD éÉ'), 'l accord ee');
  assert.deepEqual(filterGuideArticles(articles, 'accord être'), [articles[0]]);
  assert.deepEqual(filterGuideArticles(articles, 'lettres recues'), [articles[0]]);
  assert.deepEqual(filterGuideArticles(articles, 'accord virgule'), []);
  assert.deepEqual(filterGuideArticles(articles, '', 'Typographie'), [articles[1]]);
  assert.equal(articles[0].title, 'L’accord du participe');
});
test('conjugations retain their original mode order and group time tables', () => {
  const tables = [{mood:'Indicatif',tense:'Présent'}, {mood:'Subjonctif',tense:'Présent'}, {mood:'Indicatif',tense:'Imparfait'}, {tense:'Participe'}];
  const groups = groupConjugationTables(tables);
  assert.deepEqual([...groups.keys()], ['Indicatif','Subjonctif','Autres formes']);
  assert.deepEqual(groups.get('Indicatif'), [tables[0],tables[2]]);
  assert.deepEqual(groupConjugationTables(undefined), new Map());
});
