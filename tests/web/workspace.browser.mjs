/** Real-browser acceptance. Requires agent-browser and a running Sillage server.
 * Run: node tests/web/workspace.browser.mjs [http://127.0.0.1:8000]
 * Uses an isolated disposable browser session, never the user's browser profile.
 */
import { execFileSync } from 'node:child_process';
import assert from 'node:assert/strict';
const session=`sillage-acceptance-${process.pid}`;
const url=process.argv[2]||'http://127.0.0.1:8000';
function run(...args){const out=execFileSync('agent-browser',['--session',session,'--json',...args],{encoding:'utf8',timeout:40000,maxBuffer:5*1024*1024});const data=JSON.parse(out);if(!data.success)throw new Error(data.error||'Browser command failed');return data.data;}
const evaluate=(script)=>run('eval',script).result;
const wait=(script)=>run('wait','--fn',script);
// Native .click() for offscreen elements: the CLI otherwise scrolls on its first click.
const click=(selector)=>evaluate(`document.querySelector(${JSON.stringify(selector)}).click()`);
const source='😀 Café. Les chat dorment. Nous avons décider de partir.';
try{
 run('open',url);wait("document.querySelector('#history-enabled')!==null && document.querySelector('#server-state').textContent!=='Connexion…'");
 run('fill','#editor',source);
 assert.equal(evaluate("performance.getEntriesByType('resource').filter(r=>r.name.includes('/api/v1/analyze')).length"),0,'typing must never send draft');
 click('#analyze');wait("!document.querySelector('#annotated-text').hidden && document.querySelectorAll('.annotation').length===2");
 assert.equal(evaluate("document.querySelector('#annotated-text').textContent"),source);
 evaluate("[...document.querySelectorAll('.annotation')].find(n=>n.textContent==='décider').click()");
 assert.ok(evaluate("document.querySelector('.issue-message').textContent").includes('décider'));
 click('.suggestion');wait("document.querySelector('#editor').value.includes('avons décidé') && !document.querySelector('#analyze').disabled");
 assert.equal(evaluate("document.querySelectorAll('.annotation').length"),1);
 const corrected=evaluate("document.querySelector('#editor').value");
 run('open',url);wait("document.querySelector('#editor').value.length>0");assert.equal(evaluate("document.querySelector('#editor').value"),corrected,'draft survives reload');
 click('#tab-history');assert.ok(evaluate("document.querySelectorAll('.history-version').length")>=2);
 evaluate("document.querySelector('.history-version:last-child button').click()");
 assert.equal(evaluate("document.querySelector('#editor').value"),source,'version restores original');
 assert.equal(evaluate("performance.getEntriesByType('resource').filter(r=>r.name.includes('/api/v1/analyze')).length"),0,'restoring must not analyze automatically');
 click('#tab-guides');wait("document.querySelectorAll('#panel-guides .ref-list-item').length>0");
 run('fill','#ref-guide-query','participe passé');assert.ok(evaluate("document.querySelectorAll('#panel-guides .ref-list-item').length")>0);
 click('#panel-guides .ref-list-item');assert.ok(evaluate("document.querySelector('#panel-guides .ref-guide-title').textContent").toLowerCase().includes('participe'));
 click('#tab-dictionary');run('select','#ref-dictionary-mode','conjugation');run('fill','#ref-dictionary-word','écrire');evaluate("document.querySelector('#panel-dictionary form').requestSubmit()");wait("document.querySelectorAll('.ref-conjugation-table').length===1");
 click('#tab-history');evaluate("const c=document.querySelector('#history-enabled');c.checked=false;c.dispatchEvent(new Event('change',{bubbles:true}));");
 assert.equal(evaluate("localStorage.getItem('sillage.history.v1.enabled')"),'false');
 click('#tab-writing');run('fill','#editor','PRIVATE_ACCEPTANCE_DRAFT');
 // pagehide exercises the immediate save path, without a fixed sleep.
 run('open',url);assert.equal(evaluate("document.querySelector('#editor').value"),source,'private draft must not persist');
 assert.equal(evaluate("localStorage.getItem('sillage.history.v1').includes('PRIVATE_ACCEPTANCE_DRAFT')"),false);
 run('fill','#editor','Explicitly retained after enabling history.');
 click('#tab-history');evaluate("const c=document.querySelector('#history-enabled');c.checked=true;c.dispatchEvent(new Event('change',{bubbles:true}));");
 assert.equal(evaluate("localStorage.getItem('sillage.history.v1.enabled')"),'true','history can be enabled again');
 run('open',url);assert.equal(evaluate("document.querySelector('#editor').value"),'Explicitly retained after enabling history.','explicitly enabling history preserves current draft');
 run('set','viewport','390','844');click('#tab-writing');
 assert.ok(evaluate("document.documentElement.scrollWidth <= innerWidth"),'mobile must not overflow');
 assert.equal(evaluate("getComputedStyle(document.querySelector('#new-document-mobile')).display!=='none'"),true);
 click('#new-document-mobile');assert.equal(evaluate("document.querySelector('#editor').value"),'');
 console.log('Browser acceptance: annotations, correction, versions, reload, guides, conjugation, private mode and mobile OK.');
} finally {try{run('close');}catch{}}
