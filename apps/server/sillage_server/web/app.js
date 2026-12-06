import { parseLines, countWords, filterIssues, validIssueRange, errorMessage } from './review-utils.mjs';
import { annotationSegments, sortedIssues } from './annotations.mjs';
import { LocalHistory } from './local-history.mjs';
import { mountReferenceBrowser } from './reference-browser.mjs';

const $ = (id) => document.getElementById(id);
const editor = $('editor');
const categories = { spelling:'Orthographe', grammar:'Grammaire', typography:'Typographie', style:'Style', repetition:'Répétitions', inclusive:'Inclusivité' };
const severities = {error:'Erreur',warning:'À vérifier',info:'Conseil'};
const defaults = {language:'fr',reform1990:false,checkStyle:true,checkTypography:true,ignoredWords:[],ignoredRules:[]};
const demoText = "Les lettre que j'ai écris sont resté sur la table. Nous avons décider de les envoyé demain.\n\nIl est à noter que nous allons procéder à une vérification de chaque document avant de les transmettre à notre équipe. Ce projet est très intéressant et nous sommes très heureux de pouvoir y participer.\n\nLa réunion aura lieu lundi a 14h. N'oubliez pas vos document !";
let token='', analysis=null, analysisText='', analysisOptions='', selectedIssueID=null, overlapIDs=[];
let mutationEpoch=0, analysisController=null, busy=false, currentTab='revision', view='edit';
let noticeTimer, draftTimer, activeDocument=null, previewDocument=null, storageFailed=false, automaticTitle=true;
const undoStack=[];
const number = (n) => new Intl.NumberFormat('fr-FR',{maximumFractionDigits:1}).format(n);
function el(tag, className='', text) {const node=document.createElement(tag);if(className)node.className=className;if(text!==undefined)node.textContent=text;return node;}
function button(text, className, action) {const b=el('button',className,text);b.type='button';b.addEventListener('click',action);return b;}
function notify(message,isError=false,persistent=false) {clearTimeout(noticeTimer);$('notice-text').textContent=message;$('notice').hidden=false;$('notice').classList.toggle('error',isError);if(!persistent)noticeTimer=setTimeout(()=>{$('notice').hidden=true;},isError?12000:6000);}
function options() {return {language:'fr',reform1990:$('option-reform').checked,checkStyle:$('option-style').checked,checkTypography:$('option-typography').checked,ignoredWords:parseLines($('ignored-words').value),ignoredRules:parseLines($('ignored-rules').value)};}
function loadOptions(value={}) {const o={...defaults,...value};$('option-reform').checked=o.reform1990;$('option-style').checked=o.checkStyle;$('option-typography').checked=o.checkTypography;$('ignored-words').value=(o.ignoredWords||[]).join('\n');$('ignored-rules').value=(o.ignoredRules||[]).join('\n');}
const optionsKey=()=>JSON.stringify(options());
function title() {return $('document-title').value.trim()||'Sans titre';}
function date(value) {const d=new Date(value);return Number.isNaN(d.getTime())?'':d.toLocaleString('fr-FR',{day:'numeric',month:'short',hour:'2-digit',minute:'2-digit'});}
async function request(path,{method='GET',body,signal}={}) {
  const headers={Accept:'application/json'};if(token)headers.Authorization=`Bearer ${token}`;if(body!==undefined)headers['Content-Type']='application/json';
  let response;try{response=await fetch(`/api/v1/${path}`,{method,headers,body:body===undefined?undefined:JSON.stringify(body),signal,cache:'no-store',credentials:'same-origin'});}catch(e){if(e.name==='AbortError')throw e;throw new Error('Le serveur est inaccessible. Vérifiez votre connexion puis réessayez.');}
  let result;try{result=await response.json();}catch{throw new Error('La réponse du serveur est illisible. Réessayez.');}
  if(!response.ok){if(response.status===401)throw new Error('Jeton absent ou invalide. Renseignez-le dans « Connexion et API ».');throw new Error(errorMessage(result,`La requête a échoué (HTTP ${response.status}).`));}return result;
}
const references=mountReferenceBrowser({dictionaryRoot:$('panel-dictionary'),guidesRoot:$('panel-guides'),request,notify});
const localHistory=new LocalHistory({onError:(message)=>{const failure=/indisponible|n’a pas pu|dépasse la capacité/u.test(message||'');if(failure)storageFailed=true;notify(message||'L’historique local est indisponible. Exportez votre texte pour le conserver.',failure,true);updateStorageState();}});
function updateStorageState() {if(!activeDocument)return;$('history-enabled').checked=localHistory.isEnabled();$('storage-state').textContent=!localHistory.isEnabled()?'Mode privé : textes non enregistrés':storageFailed?'Historique en mémoire : export conseillé':'Enregistrement dans ce navigateur';}
function saveDraft() {
  clearTimeout(draftTimer);if(!activeDocument)return;
  try{const previous=localHistory.get(activeDocument);if(!previous)return;
    if(previous.title!==title()||previous.text!==editor.value||JSON.stringify(previous.options)!==optionsKey())localHistory.saveDraft(activeDocument,{title:title(),text:editor.value,options:options()});if(storageFailed&&localHistory.isEnabled()&&localHistory.flush())storageFailed=false;updateStorageState();if(!storageFailed)$('document-state').textContent=localHistory.isEnabled()?'Enregistré dans ce navigateur':'Mode privé : conservé dans cet onglet';renderRecent();}catch{notify('L’enregistrement local a échoué. Exportez le texte pour le conserver.',true);}
}
function scheduleDraft() {clearTimeout(draftTimer);$('document-state').textContent=localHistory.isEnabled()?'Enregistrement…':'Mode privé : conservé dans cet onglet';draftTimer=setTimeout(saveDraft,600);}
function checkpoint(label,text=editor.value) {if(!activeDocument)return;localHistory.checkpoint(activeDocument,{text,options:options(),label});renderRecent();}
function remember() {const entry={text:editor.value,title:title(),options:options()};if(!undoStack.length||undoStack.at(-1).text!==entry.text)undoStack.push(entry);if(undoStack.length>20)undoStack.shift();}
function setBusy(value) {busy=value;$('analyze').disabled=value||!editor.value.trim();$('analyze').replaceChildren(document.createTextNode(value?'Analyse en cours…':'Analyser le texte'));$('panel-writing').setAttribute('aria-busy',String(value));document.querySelectorAll('.suggestion').forEach(b=>{b.disabled=value;});}
function updateCounters() {const words=countWords(editor.value);$('editor-count').textContent=`${number(words)} ${words>1?'mots':'mot'} · ${number([...editor.value].length)} caractères`;$('analyze').disabled=busy||!editor.value.trim();$('copy').disabled=!editor.value;$('download').disabled=!editor.value;$('undo').disabled=!undoStack.length;}
function setView(next,{focus=false}={}) {
  if(next==='review'&&!currentAnalysis())return;
  view=next;editor.hidden=next!=='edit';$('annotated-text').hidden=next!=='review';
  for(const name of ['edit','review']){$(`view-${name}`).classList.toggle('active',next===name);$(`view-${name}`).setAttribute('aria-pressed',String(next===name));}
  $('editor-help').textContent=next==='review'?'Cliquez sur un passage coloré pour choisir sa correction. Les suggestions ne sont appliquées qu’à votre demande.':'L’analyse est lancée uniquement à votre demande. Les passages signalés deviennent cliquables dans la vue Réviser.';
  if(focus)(next==='edit'?editor:$('annotated-text')).focus();
}
function emptyDetail(heading,message,ornament=true) {const box=el('div','empty-review');if(ornament){const sign=el('span','fleuron','❧');sign.setAttribute('aria-hidden','true');box.append(sign);}box.append(el('h3','',heading),el('p','',message));$('correction-detail').replaceChildren(box);}
function invalidate(message='Texte modifié : relancez l’analyse.') {
  mutationEpoch++;analysisController?.abort();analysisController=null;setBusy(false);const had=Boolean(analysis);analysis=null;analysisText='';analysisOptions='';selectedIssueID=null;overlapIDs=[];
  $('annotated-text').replaceChildren();$('view-review').disabled=true;$('review-count').textContent='';$('issue-total').hidden=true;$('revision-filters').hidden=true;$('issue-navigation').hidden=true;$('issue-list').replaceChildren();
  setView('edit');$('analysis-state').textContent=editor.value.trim()?'À analyser':'À votre rythme.';
  if(had||editor.value)emptyDetail('Une nouvelle lecture ?',message);else emptyDetail('Un regard sur chaque mot.','Analysez votre texte : tous les passages à revoir apparaîtront directement dans la page.');updateCounters();
}
function currentAnalysis() {return analysis&&analysisText===editor.value&&analysisOptions===optionsKey();}
function visibleIssues() {return analysis?filterIssues(sortedIssues(editor.value,analysis.issues),$('category-filter').value,$('severity-filter').value):[];}
function renderAnnotations() {
  const root=$('annotated-text'),scroll=root.scrollTop,fragment=document.createDocumentFragment(),issues=visibleIssues(),byID=new Map(issues.map(i=>[i.id,i]));
  for(const segment of annotationSegments(editor.value,issues)){
    if(!segment.issueIDs.length){fragment.append(document.createTextNode(segment.text));continue;}
    const issue=byID.get(segment.issueIDs[0]);const mark=el('mark',`annotation category-${issue.category}`);mark.dataset.issueIds=JSON.stringify(segment.issueIDs);mark.setAttribute('role','button');mark.tabIndex=0;
    mark.title=segment.issueIDs.length>1?`${segment.issueIDs.length} détections sur ce passage`:issue.message;
    mark.setAttribute('aria-label',`${segment.text||'Insertion'} : ${mark.title}`);
    if(segment.start===segment.end){mark.classList.add('insertion');mark.setAttribute('aria-label',`Insertion : ${issue.message}`);}else mark.textContent=segment.text;
    mark.classList.toggle('selected',segment.issueIDs.includes(selectedIssueID));
    const activate=()=>{overlapIDs=segment.issueIDs;selectIssue(byID.get(segment.issueIDs.includes(selectedIssueID)?selectedIssueID:segment.issueIDs[0]),{fromText:true});};
    mark.addEventListener('click',activate);mark.addEventListener('keydown',e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();activate();}});fragment.append(mark);
  }
  root.replaceChildren(fragment);root.scrollTop=scroll;
}
function updateSelectedMarks() {for(const mark of $('annotated-text').querySelectorAll('.annotation'))mark.classList.toggle('selected',JSON.parse(mark.dataset.issueIds).includes(selectedIssueID));}
function renderIssueList() {
  const issues=visibleIssues(),fragment=document.createDocumentFragment();
  const selected=Math.max(0,issues.findIndex(i=>i.id===selectedIssueID)),start=Math.max(0,selected-35),rows=issues.slice(start,start+80);
  for(const issue of rows){const row=button('','issue-row',()=>{overlapIDs=[];selectIssue(issue,{scrollText:true});});row.dataset.issueId=issue.id;row.classList.toggle('active',issue.id===selectedIssueID);if(issue.id===selectedIssueID)row.setAttribute('aria-current','true');row.title=issue.message;row.append(el('i',`category-dot ${issue.category}`),el('strong','',issue.original||'Insertion'),el('span','',categories[issue.category]||issue.category));fragment.append(row);}
  $('issue-list').replaceChildren(fragment);
}
function renderDetail() {
  const issues=visibleIssues(),issue=issues.find(i=>i.id===selectedIssueID);
  $('issue-navigation').hidden=!issues.length;
  $('issue-position').textContent=issue?`${issues.findIndex(i=>i.id===issue.id)+1} / ${issues.length}`:'';
  if(!issue){emptyDetail(analysis?.issues.length?'Aucun passage pour ce filtre.':'Aucune alerte détectée.',analysis?.issues.length?'Choisissez une autre catégorie ou un autre niveau.':'Une dernière relecture reste utile pour vérifier les nuances.');return;}
  const root=$('correction-detail'),fragment=document.createDocumentFragment();
  if(overlapIDs.length>1){const choices=el('div','issue-overlap');choices.setAttribute('aria-label','Plusieurs détections sur ce passage');for(const id of overlapIDs){const other=issues.find(i=>i.id===id);if(other){const b=button(categories[other.category]||'Détection','',()=>selectIssue(other,{fromText:true}));b.setAttribute('aria-pressed',String(id===issue.id));choices.append(b);}}fragment.append(choices);}
  const kind=el('div','issue-kind');kind.append(el('i',`category-dot ${issue.category}`),document.createTextNode(`${categories[issue.category]||issue.category} · ${severities[issue.severity]||issue.severity}`));fragment.append(kind,el('h3','issue-message',issue.message));
  const quote=el('p','issue-quote');quote.append(el('mark','',issue.original||'Insertion'));fragment.append(quote);
  if(issue.suggestions?.length){const choices=el('div','suggestions');for(const replacement of issue.suggestions){const b=button(replacement||'Supprimer ce passage','suggestion',()=>applySuggestion(issue,replacement));b.disabled=busy;choices.append(b);}fragment.append(choices,el('p','suggestion-help','Choisissez une suggestion pour l’appliquer.'));}else fragment.append(el('p','suggestion-help','Une piste à examiner dans le contexte, sans remplacement automatique.'));
  if(issue.explanation&&issue.explanation!==issue.message)fragment.append(el('p','issue-explanation',issue.explanation));
  const actions=el('div','detail-actions');if(issue.guideID)actions.append(button('Lire le guide','text-button',()=>{switchTab('guides');references.showGuide(issue.guideID);}));
  if(issue.original)actions.append(button('Dans le dictionnaire','text-button',()=>{switchTab('dictionary');references.consultWord(issue.original);}));
  actions.append(button('Modifier moi-même','text-button',()=>{setView('edit',{focus:true});editor.setSelectionRange(issue.start,issue.start+issue.length);}));fragment.append(actions);
  const detail=el('details','issue-detail');detail.append(el('summary','','Source et règle'),el('p','',`${issue.source||'Sillage'} · ${issue.ruleID}`));
  const ignore=el('div','detail-actions');ignore.append(button('Ignorer cette règle','text-button',()=>{$('ignored-rules').value=[...new Set([...parseLines($('ignored-rules').value),issue.ruleID])].join('\n');invalidate('Les préférences ont changé. Relancez l’analyse.');scheduleDraft();}));
  if(issue.category==='spelling'&&issue.original)ignore.append(button('Ignorer ce mot','text-button',()=>{$('ignored-words').value=[...new Set([...parseLines($('ignored-words').value),issue.original])].join('\n');invalidate('Le mot a été ajouté aux préférences. Relancez l’analyse.');scheduleDraft();}));detail.append(ignore);fragment.append(detail,button('Revenir au texte','text-button back-to-text',()=>{$('annotated-text').scrollIntoView({block:'center'});$('annotated-text').focus();}));root.replaceChildren(fragment);
}
function selectIssue(issue,{fromText=false,scrollText=false}={}) {
  if(!issue||!currentAnalysis()||!validIssueRange(editor.value,issue))return;selectedIssueID=issue.id;setView('review');updateSelectedMarks();renderDetail();renderIssueList();
  if(scrollText){const mark=[...$('annotated-text').querySelectorAll('.annotation')].find(n=>JSON.parse(n.dataset.issueIds).includes(issue.id));mark?.scrollIntoView({block:'center',inline:'nearest'});mark?.focus({preventScroll:true});}
  if(fromText&&matchMedia('(max-width:760px)').matches)$('correction-detail').scrollIntoView({block:'center'});
}
function renderReview({rebuild=true}={}) {
  const issues=visibleIssues();if(!issues.some(i=>i.id===selectedIssueID))selectedIssueID=issues[0]?.id||null;
  $('issue-total').hidden=false;$('issue-total').textContent=issues.length===analysis.issues.length?number(issues.length):`${number(issues.length)} / ${number(analysis.issues.length)}`;
  $('revision-filters').hidden=!analysis.issues.length;$('view-review').disabled=false;$('review-count').textContent=number(analysis.issues.length);
  if(rebuild)renderAnnotations();else updateSelectedMarks();renderDetail();renderIssueList();
}
function acceptAnalysis(result,text,optKey,preferredStart=null) {
  if(!result||!Array.isArray(result.issues)||typeof result.revision!=='string')throw new Error('La réponse d’analyse est incomplète. Relancez la vérification.');
  analysis=result;analysisText=text;analysisOptions=optKey;overlapIDs=[];
  const ordered=visibleIssues();selectedIssueID=(preferredStart===null?ordered[0]:ordered.find(i=>i.start>=preferredStart)||ordered[0])?.id||null;
  renderReview();setView('review');$('analysis-state').textContent=`Analyse à jour · ${result.issues.length} ${result.issues.length>1?'détections':'détection'}`;
  if(result.engine&&!result.engine.available)notify(result.engine.message||'Le moteur grammatical est indisponible.',true,true);
}
async function analyzeText() {
  if(busy||!editor.value.trim())return;saveDraft();checkpoint('Avant analyse');analysisController?.abort();const controller=new AbortController();analysisController=controller;
  const epoch=mutationEpoch,text=editor.value,opt=options(),key=JSON.stringify(opt),origin=document.activeElement;setBusy(true);$('analysis-state').textContent='Vérification du texte…';
  try{const result=await request('analyze',{method:'POST',body:{text,options:opt},signal:controller.signal});if(epoch!==mutationEpoch||controller.signal.aborted)return;const focusText=currentTab==='revision'&&(document.activeElement===origin||document.activeElement===document.body);acceptAnalysis(result,text,key);if(focusText)$('annotated-text').focus({preventScroll:true});if(!result.issues.length)notify('Analyse terminée : aucune alerte détectée.');}
  catch(e){if(e.name!=='AbortError'&&epoch===mutationEpoch){notify(e.message,true,true);$('analysis-state').textContent='Analyse interrompue';}}
  finally{if(analysisController===controller){analysisController=null;setBusy(false);}}
}
async function applySuggestion(issue,replacement) {
  if(busy||!currentAnalysis()||!validIssueRange(editor.value,issue))return;
  const controller=new AbortController();analysisController=controller;const epoch=mutationEpoch,text=editor.value,opt=options(),key=JSON.stringify(opt),origin=document.activeElement;setBusy(true);
  try{const result=await request('apply',{method:'POST',body:{text,revision:analysis.revision,corrections:[{issueID:issue.id,replacement}],options:opt},signal:controller.signal});if(epoch!==mutationEpoch||controller.signal.aborted)return;if(typeof result.text!=='string'||!result.analysis)throw new Error('Réponse de correction incomplète. Votre texte a été conservé.');
    remember();checkpoint('Avant correction');editor.value=result.text;saveDraft();checkpoint('Après correction');updateCounters();acceptAnalysis(result.analysis,result.text,key,issue.start);notify('Correction appliquée. Les autres passages sont à jour.');}
  catch(e){if(e.name!=='AbortError'&&epoch===mutationEpoch)notify(e.message,true,true);}
  finally{if(analysisController===controller){analysisController=null;setBusy(false);if(currentTab==='revision'&&currentAnalysis()){const target=$('annotated-text').querySelector('.annotation.selected')||$('annotated-text');target.focus({preventScroll:true});}}}
}
function navigateIssue(direction) {const issues=visibleIssues();if(!issues.length)return;const index=issues.findIndex(i=>i.id===selectedIssueID);overlapIDs=[];selectIssue(issues[(index+direction+issues.length)%issues.length],{scrollText:true});}
function switchTab(name) {currentTab=name;for(const tab of ['writing','dictionary','guides','history']){const active=tab===name;$(`panel-${tab}`).hidden=!active;$(`tab-${tab}`).classList.toggle('active',active);if(active)$(`tab-${tab}`).setAttribute('aria-current','page');else $(`tab-${tab}`).removeAttribute('aria-current');}if(name==='history'){saveDraft();renderHistory();}else if(name==='dictionary'||name==='guides')references.enter(name);}
async function refreshStatus(showError=false) {try{const state=await request('status');const ok=state.engine?.available!==false;$('server-state').textContent=ok?'Moteur disponible':'Moteur à vérifier';$('server-state').classList.toggle('disconnected',!ok);if(showError&&!ok)notify('Le moteur grammatical est indisponible.',true);return state;}catch(e){$('server-state').textContent='Connexion à vérifier';$('server-state').classList.add('disconnected');if(showError)notify(e.message,true,true);return null;}}
function renderRecent() {const docs=localHistory.list().filter(d=>d.text||d.title!=='Sans titre').slice(0,5);const f=document.createDocumentFragment();for(const doc of docs){const b=button('','recent-document',()=>openDocument(doc.id));b.classList.toggle('active',doc.id===activeDocument);b.append(el('strong','',doc.title||'Sans titre'),el('span','',date(doc.updatedAt)));f.append(b);}if(!docs.length)f.append(el('p','sidebar-empty','Vos textes apparaîtront ici.'));$('recent-list').replaceChildren(f);}
function openDocument(id,{skipSave=false}={}) {if(!skipSave)saveDraft();const doc=localHistory.activate(id);if(!doc)return;activeDocument=doc.id;automaticTitle=!doc.title||doc.title==='Sans titre';editor.value=doc.text;$('document-title').value=doc.title||'Sans titre';loadOptions(doc.options);undoStack.length=0;invalidate('Texte retrouvé. Lancez une analyse pour le vérifier.');switchTab('revision');updateStorageState();renderRecent();$('document-state').textContent=localHistory.isEnabled()?'Enregistré dans ce navigateur':'Mode privé : conservé dans cet onglet';}
function newDocument() {saveDraft();const doc=localHistory.create({title:'Sans titre',text:'',options:options()});activeDocument=doc.id;automaticTitle=true;editor.value='';$('document-title').value='Sans titre';undoStack.length=0;invalidate();switchTab('revision');updateStorageState();renderRecent();editor.focus();}
function replaceText(text,name=null) {remember();checkpoint('Avant remplacement');editor.value=text;if(name){$('document-title').value=name;automaticTitle=false;}invalidate();saveDraft();checkpoint('Texte importé');}
function renderHistory() {
  const docs=localHistory.list(),fragment=document.createDocumentFragment();if(!docs.some(d=>d.id===previewDocument))previewDocument=docs[0]?.id||null;
  for(const doc of docs){const b=button('','history-item',()=>{previewDocument=doc.id;renderHistory();});b.classList.toggle('active',doc.id===previewDocument);if(doc.id===previewDocument)b.setAttribute('aria-current','true');b.append(el('strong','',doc.title||'Sans titre'),el('span','',`${number(countWords(doc.text))} mots · ${date(doc.updatedAt)}`));fragment.append(b);}
  if(!docs.length)fragment.append(el('p','reference-empty','Aucun texte enregistré. Revenez écrire dans l’espace Rédaction.'));$('history-list').replaceChildren(fragment);renderHistoryDetail(docs.find(d=>d.id===previewDocument));updateStorageState();
}
function removeHistoryDocument(documentID) {
  if(!confirm('Supprimer ce texte et toutes ses versions de ce navigateur ?'))return;
  const isActive=documentID===activeDocument;
  if(isActive)clearTimeout(draftTimer);
  const result=localHistory.remove(documentID);
  if(!result.ok){
    renderHistory();
    notify('Le texte n’a pas pu être supprimé de ce navigateur. Réessayez ou effacez les données du site.',true,true);
    return;
  }
  if(isActive){
    const replacement=result.current;
    if(replacement)openDocument(replacement.id,{skipSave:true});
    else{
      const fresh=localHistory.create({title:'Sans titre',text:'',options:options()});
      activeDocument=fresh.id;automaticTitle=true;editor.value='';$('document-title').value='Sans titre';
      undoStack.length=0;invalidate();
    }
  }
  renderRecent();renderHistory();notify('Texte supprimé de ce navigateur.');
}
function clearHistory() {
  if(!confirm('Effacer tous les textes et versions de ce navigateur ? Le texte ouvert restera dans cet onglet.'))return;
  clearTimeout(draftTimer);
  const draft={title:title(),text:editor.value,options:options()};
  const result=localHistory.clear();
  if(!result.ok){
    renderHistory();
    notify('L’historique n’a pas pu être effacé de ce navigateur. Réessayez ou effacez les données du site.',true,true);
    return;
  }
  const privateChoicePersisted=localHistory.setEnabled(false);
  activeDocument=localHistory.create(draft).id;previewDocument=null;
  renderRecent();renderHistory();updateStorageState();
  if(!privateChoicePersisted){
    notify('Historique effacé. Le texte ouvert reste privé dans cet onglet, mais ce choix n’a pas pu être enregistré pour le prochain chargement.',true,true);
    return;
  }
  notify('Historique effacé. Le texte ouvert reste en mode privé.',false,true);
}
function renderHistoryDetail(doc) {
  const root=$('history-detail');if(!doc){root.replaceChildren(el('p','reference-empty','Les textes et leurs versions apparaîtront ici.'));return;}
  const f=document.createDocumentFragment();f.append(el('h2','',doc.title||'Sans titre'),el('p','subtle',`Dernier brouillon du ${date(doc.updatedAt)}`));
  const actions=el('div','history-actions');actions.append(button('Ouvrir ce texte','primary-button',()=>openDocument(doc.id)),button('Supprimer ce texte','quiet-button danger-text',()=>removeHistoryDocument(doc.id)));f.append(actions,el('p','history-preview',doc.text||'Texte vide.'));
  f.append(el('h3','',`Versions enregistrées (${doc.versions.length})`));const versions=el('div','history-versions');
  for(const version of [...doc.versions].sort((a,b)=>new Date(b.createdAt)-new Date(a.createdAt))){const entry=el('details','history-version');entry.append(el('summary','',`${version.label||'Version'} · ${date(version.createdAt)}`),el('pre','',version.text));entry.append(button('Restaurer cette version','text-button',()=>{saveDraft();const restored=localHistory.restore(doc.id,version.id);if(restored){openDocument(doc.id,{skipSave:true});notify('Version restaurée. Le brouillon précédent reste dans les versions.');}}));versions.append(entry);}
  if(!doc.versions.length)versions.append(el('p','subtle','Une version est conservée lors d’une analyse ou d’une correction.'));f.append(versions);root.replaceChildren(f);
}
editor.addEventListener('input',()=>{if(automaticTitle){const line=editor.value.trim().split(/\r?\n/u)[0]||'';$('document-title').value=line.slice(0,65)||'Sans titre';}invalidate();scheduleDraft();});$('document-title').addEventListener('input',()=>{automaticTitle=false;scheduleDraft();});
$('analyze').addEventListener('click',analyzeText);$('view-edit').addEventListener('click',()=>setView('edit',{focus:true}));$('view-review').addEventListener('click',()=>setView('review',{focus:true}));
$('previous-issue').addEventListener('click',()=>navigateIssue(-1));$('next-issue').addEventListener('click',()=>navigateIssue(1));
for(const id of ['category-filter','severity-filter'])$(id).addEventListener('change',()=>{overlapIDs=[];if(currentAnalysis())renderReview();});
for(const id of ['option-style','option-typography','option-reform','ignored-words','ignored-rules'])$(id).addEventListener('input',()=>{invalidate('Les préférences ont changé. Relancez l’analyse.');scheduleDraft();});
for(const name of ['revision','dictionary','guides','history'])$(`tab-${name}`).addEventListener('click',()=>switchTab(name));
for(const id of ['preferences-open','preferences-inline'])$(id).addEventListener('click',()=>$('preferences-dialog').showModal());
for(const id of ['new-document','new-document-mobile'])$(id).addEventListener('click',newDocument);
$('demo').addEventListener('click',()=>{if(editor.value&&editor.value!==demoText&&!confirm('Remplacer le texte par l’exemple ? Le texte précédent restera dans les versions locales.'))return;replaceText(demoText,'Exemple de rédaction');notify('Exemple chargé. Lancez l’analyse pour voir les passages à corriger.');});
$('undo').addEventListener('click',()=>{const previous=undoStack.pop();if(!previous)return;checkpoint('Avant annulation');editor.value=previous.text;$('document-title').value=previous.title;loadOptions(previous.options);invalidate('Version précédente rétablie. Relancez l’analyse.');saveDraft();notify('Modification annulée.');});
$('copy').addEventListener('click',async()=>{try{await navigator.clipboard.writeText(editor.value);notify('Texte copié.');}catch{setView('edit',{focus:true});editor.select();notify('Texte sélectionné. Utilisez le raccourci Copier.',true);}});
$('download').addEventListener('click',()=>{const blob=new Blob([editor.value],{type:'text/plain;charset=utf-8'}),url=URL.createObjectURL(blob),link=el('a');link.href=url;link.download=`${title().replace(/[^\p{L}\p{N}\s_-]/gu,'').trim()||'sillage-texte'}.txt`;document.body.append(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);});
$('import-open').addEventListener('click',()=>$('file-input').click());$('file-input').addEventListener('change',async()=>{const file=$('file-input').files[0];$('file-input').value='';if(!file)return;if(!/\.(txt|md|markdown)$/iu.test(file.name)||file.size>800000){notify('Choisissez un texte .txt ou .md UTF-8 de 200 000 caractères maximum.',true);return;}const epoch=mutationEpoch,id=activeDocument;try{const text=new TextDecoder('utf-8',{fatal:true}).decode(await file.arrayBuffer());if([...text].length>200000||text.includes('\0'))throw new Error();if(epoch!==mutationEpoch||id!==activeDocument){notify('Le texte a changé pendant l’import. Sélectionnez à nouveau le fichier.',true);return;}if(editor.value&&!confirm('Remplacer le texte par le fichier ? Le brouillon précédent sera conservé dans les versions locales.'))return;replaceText(text,file.name.replace(/\.[^.]+$/u,''));notify('Fichier importé.');}catch{notify('Le fichier est illisible, trop long ou n’est pas un texte UTF-8.',true);}});
$('history-enabled').addEventListener('change',()=>{
  const enabled=$('history-enabled').checked;saveDraft();
  const persisted=localHistory.setEnabled(enabled);
  storageFailed=false;
  if(enabled&&persisted&&!localHistory.flush())storageFailed=true;
  updateStorageState();
  if(!persisted){
    notify('Le choix de conservation n’a pas pu être enregistré. Votre texte reste dans cet onglet ; réessayez ou exportez-le avant de recharger.',true,true);
    return;
  }
  if(storageFailed){
    notify('L’historique est activé, mais le brouillon n’a pas pu être enregistré. Réessayez ou exportez-le avant de fermer cet onglet.',true,true);
    return;
  }
  notify(localHistory.isEnabled()?'L’historique local est activé.':'Mode privé activé. Les anciens textes restent disponibles ; les nouveaux changements ne seront pas enregistrés.',false,true);
});
$('clear-history').addEventListener('click',clearHistory);
$('connection-open').addEventListener('click',()=>{$('api-token').value='';$('connection-dialog').showModal();});$('connection-form').addEventListener('submit',async e=>{e.preventDefault();token=$('api-token').value.trim();$('api-token').value='';$('connection-dialog').close();references.connectionChanged();invalidate('La connexion a changé. Relancez l’analyse.');if(await refreshStatus(true))notify('Connexion établie.');});$('connection-dialog').addEventListener('close',()=>{$('api-token').value='';});
$('notice-close').addEventListener('click',()=>{clearTimeout(noticeTimer);$('notice').hidden=true;});
document.addEventListener('keydown',e=>{if((e.metaKey||e.ctrlKey)&&e.key==='Enter'&&currentTab==='revision'&&!document.querySelector('dialog[open]')){e.preventDefault();analyzeText();}if(e.altKey&&(e.key==='ArrowDown'||e.key==='ArrowUp')&&currentTab==='revision'&&currentAnalysis()){e.preventDefault();navigateIssue(e.key==='ArrowDown'?1:-1);}});
window.addEventListener('storage',event=>{if(localHistory.handleStorageChange(event.key)){clearTimeout(draftTimer);updateStorageState();renderRecent();if(currentTab==='history')renderHistory();$('document-state').textContent='Historique modifié dans un autre onglet : brouillon en mémoire';}});
window.addEventListener('pagehide',saveDraft);document.addEventListener('visibilitychange',()=>{if(document.visibilityState==='hidden')saveDraft();});
$('mcp-url').textContent=`${location.origin}/mcp`;
const initial=localHistory.current()||localHistory.create({title:'Sans titre',text:'',options:defaults});activeDocument=initial.id;automaticTitle=!initial.title||initial.title==='Sans titre';editor.value=initial.text;$('document-title').value=initial.title||'Sans titre';loadOptions(initial.options);updateCounters();renderRecent();updateStorageState();if(initial.text){$('document-state').textContent='Brouillon retrouvé dans ce navigateur';emptyDetail('Votre texte vous attend.','Lancez une nouvelle analyse pour retrouver ses annotations.');}refreshStatus();
