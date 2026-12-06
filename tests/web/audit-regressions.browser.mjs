/** Audit regressions against the real UI. Requires agent-browser and a running
 * Sillage server. Uses one disposable browser profile, no user documents.
 * Run: node tests/web/audit-regressions.browser.mjs [http://127.0.0.1:8000]
 */
import { execFileSync } from 'node:child_process';
import assert from 'node:assert/strict';
const session = `sillage-audit-regressions-${process.pid}`;
const url = process.argv[2] || 'http://127.0.0.1:8000';
function run(...args) {
  const data = JSON.parse(execFileSync('agent-browser', ['--session', session, '--json', ...args],
    { encoding: 'utf8', timeout: 40000, maxBuffer: 5 * 1024 * 1024 }));
  if (!data.success) throw new Error(data.error || 'Browser command failed');
  return data.data;
}
const evaluate = (script) => run('eval', script).result;
const click = (selector) => evaluate(`document.querySelector(${JSON.stringify(selector)}).click()`);
const wait = (script) => run('wait', '--fn', script);
const text = (selector) => evaluate(`document.querySelector(${JSON.stringify(selector)}).textContent`);
try {
  run('open', url);
  wait("document.querySelector('#server-state').textContent!=='Connexion…'");
  evaluate('window.confirm = () => true');
  run('fill', '#editor', 'CLEAR_FAILURE_MARKER'); click('#tab-history');
  assert.ok(evaluate("localStorage.getItem('sillage.history.v1').includes('CLEAR_FAILURE_MARKER')"));
  evaluate(`window.originalRemoveItem = Storage.prototype.removeItem;
    Storage.prototype.removeItem = function(key) {
      if (key==='sillage.history.v1') throw new DOMException('Denied','SecurityError');
      return window.originalRemoveItem.call(this,key);
    };`);
  click('#clear-history');
  assert.ok(text('#notice-text').includes('n’a pas pu être effacé'));
  assert.equal(evaluate("document.querySelector('#notice').classList.contains('error')"), true);
  assert.ok(evaluate("localStorage.getItem('sillage.history.v1').includes('CLEAR_FAILURE_MARKER')"));
  assert.ok(evaluate("document.querySelectorAll('.history-item').length") > 0, 'failed erase must remain retryable');
  assert.equal(evaluate("document.querySelector('#editor').value"), 'CLEAR_FAILURE_MARKER');
  evaluate('Storage.prototype.removeItem = window.originalRemoveItem');
  click('#clear-history');
  assert.equal(evaluate("localStorage.getItem('sillage.history.v1')"), null);
  assert.ok(text('#notice-text').startsWith('Historique effacé.'));
  run('open', url); evaluate('window.confirm = () => true');
  assert.equal(evaluate("document.querySelector('#editor').value"), '', 'erased content must not return after reload');

  click('#tab-history');
  evaluate("{const c=document.querySelector('#history-enabled');c.checked=true;c.dispatchEvent(new Event('change',{bubbles:true}))}");
  click('#tab-writing'); run('fill', '#editor', 'REMOVE_FAILURE_MARKER'); click('#tab-history');
  evaluate(`window.originalSetItem = Storage.prototype.setItem;
    Storage.prototype.setItem = function(key,value) {
      if (key==='sillage.history.v1') throw new DOMException('Full','QuotaExceededError');
      return window.originalSetItem.call(this,key,value);
    };`);
  click('#history-detail .danger-text');
  assert.ok(text('#notice-text').includes('n’a pas pu être supprimé'));
  assert.ok(evaluate("localStorage.getItem('sillage.history.v1').includes('REMOVE_FAILURE_MARKER')"));
  assert.equal(evaluate("document.querySelector('#editor').value"), 'REMOVE_FAILURE_MARKER');
  evaluate('Storage.prototype.setItem = window.originalSetItem');
  click('#history-detail .danger-text');
  assert.ok(!evaluate("localStorage.getItem('sillage.history.v1') || ''").includes('REMOVE_FAILURE_MARKER'));
  assert.ok(text('#notice-text').startsWith('Texte supprimé'));

  // The preference itself can fail independently of draft storage.
  evaluate(`window.originalSetItem = Storage.prototype.setItem;
    Storage.prototype.setItem = function(key,value) {
      if (key==='sillage.history.v1.enabled') throw new DOMException('Denied','SecurityError');
      return window.originalSetItem.call(this,key,value);
    };`);
  evaluate("{const c=document.querySelector('#history-enabled');c.checked=false;c.dispatchEvent(new Event('change',{bubbles:true}))}");
  assert.ok(text('#notice-text').includes('n’a pas pu être enregistré'));
  assert.equal(evaluate("document.querySelector('#notice').classList.contains('error')"), true);
  evaluate('Storage.prototype.setItem = window.originalSetItem');

  // A first failed conjugation must expose loading and error on a narrow screen.
  run('set', 'viewport', '390', '844'); click('#tab-dictionary');
  evaluate(`window.auditFetch=window.fetch;
    window.fetch=(input,init)=>String(input).includes('/conjugate?')
      ? window.auditFetch(input,init).then(response=>new Promise(resolve=>{
          window.releaseConjugation=()=>resolve(response);
        })) : window.auditFetch(input,init);`);
  run('select', '#ref-dictionary-mode', 'conjugation'); run('fill', '#ref-dictionary-word', 'zzzzzzz');
  evaluate("document.querySelector('#panel-dictionary form').requestSubmit()");
  wait("typeof window.releaseConjugation==='function'");
  assert.equal(evaluate("getComputedStyle(document.querySelector('#panel-dictionary .ref-reader')).display!=='none'"), true);
  assert.ok(text('#panel-dictionary .ref-reading-content').includes('Consultation de la conjugaison'));
  evaluate('window.releaseConjugation()');
  wait("document.querySelector('#panel-dictionary .ref-empty h3')?.textContent==='Conjugaison indisponible'");
  assert.equal(evaluate("getComputedStyle(document.querySelector('#panel-dictionary .ref-reader')).display!=='none'"), true);
  assert.equal(evaluate("document.querySelector('#panel-dictionary .ref-reader').getAttribute('aria-busy')"), 'false');

  // Fixed fixture notices avoid depending on the optional multi-GB dictionary.
  run('set', 'viewport', '1280', '844');
  evaluate(`window.fetch=(input,init)=>{
    const path=String(input);
    const json=value=>new Response(JSON.stringify(value),{headers:{'Content-Type':'application/json'}});
    if(path.includes('/lookup?')) return Promise.resolve(json({entries:[{
      id:'fixture-verb',word:'écrire',partOfSpeech:'verbe',definitions:['Définition de test.'],
      synonyms:[],antonyms:[],related:[],forms:[],examples:[],source:'Fixture de test',license:'test'
    }]}));
    if(path.includes('/search?')) return Promise.resolve(json({words:[]}));
    if(path.includes('/conjugate?')) return new Promise(resolve=>{
      window.releaseConjugation=()=>resolve(json({verb:'écrire',tables:[{mood:'Indicatif',tense:'Présent',forms:[{pronoun:'je',form:'écris'}]}]}));
    });
    return window.auditFetch(input,init);
  };`);
  run('select', '#ref-dictionary-mode', 'definitions'); run('fill', '#ref-dictionary-word', 'écrire');
  evaluate("document.querySelector('#panel-dictionary form').requestSubmit()");
  wait("document.querySelector('#ref-entry-tab-conjugation')!==null");
  evaluate('window.releaseConjugation=null'); click('#ref-entry-tab-conjugation');
  wait("typeof window.releaseConjugation==='function'");
  click('#panel-dictionary .ref-list-item');
  assert.ok(text('#panel-dictionary .ref-definitions').includes('Définition de test.'));
  evaluate('window.releaseConjugation()');
  evaluate('(async()=>{await new Promise(requestAnimationFrame);return true})()');
  assert.equal(evaluate("document.querySelectorAll('#panel-dictionary .ref-conjugation-table').length"), 0);
  assert.ok(text('#panel-dictionary .ref-definitions').includes('Définition de test.'));
  assert.equal(evaluate("document.querySelector('#panel-dictionary .ref-reader').getAttribute('aria-busy')"), 'false');
  // A mode selection is also a newer navigation choice, not a new fetch.
  evaluate('window.releaseConjugation=null'); click('#ref-entry-tab-conjugation');
  wait("typeof window.releaseConjugation==='function'");
  run('select', '#ref-dictionary-mode', 'search');
  evaluate('window.releaseConjugation()');
  evaluate('(async()=>{await new Promise(requestAnimationFrame);return true})()');
  assert.equal(evaluate("document.querySelectorAll('#panel-dictionary .ref-conjugation-table').length"), 0);
  assert.ok(text('#panel-dictionary .ref-definitions').includes('Définition de test.'));
  console.log('Audit browser regressions: deletion failures/retry, private preference failure, mobile conjugation error and stale navigation OK.');
} finally { try { run('close'); } catch {} }
