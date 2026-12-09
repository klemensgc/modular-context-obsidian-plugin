/** Isolated preview: synthetic agents, real HTTP/decision handlers, zero terminal IO.
 * Bundle with esbuild, run with node. Nine scenarios use 47931–47939; monitor and overview also carry sessions days old
 * (and one only "today") so the lanes' time window shows. */
import { startDockServer, DOCK_SETTINGS_DEFAULTS, applyDockSettingsPatch, type Commander, type DockAgent, type DockBoardSettings } from '@mc/daemon';
import { randomUUID } from 'node:crypto';
import { createRequire } from 'node:module';
// the pets listing (dock-pets.ts) reads ~/.codex/pets through require(); this bundle is ESM, so give it a require
(globalThis as any).require ??= createRequire(import.meta.url);
const scenarios = ['monitor', 'overview', 'quiet', 'approve', 'ask', 'plan', 'nudge', 'offline', 'recovered'];
const started = Date.now();
const sleep = (ms: number) => new Promise(r => setTimeout(r, ms));
/** Canned commander so the master tab renders every state (pet mode and chat): plan after 1.2 s, transcribe after 0.9 s, send always confirms.
 *  A message containing "error" yields an unusable plan (the page's own error line); one containing "?" yields an answer without prompts. */
const fakeCommander = (agentsOf: () => DockAgent[]): Commander => ({
  capabilities: () => ({ name: 'Glauka' as const, plannerAvailable: true, directAvailable: true, transcription: true, maxMessageChars: 4000, maxTargets: 8 }),
  async transcribe() { await sleep(900); return 'Sprawdź, czy onboarding sklepu przeszedł testy, i daj mi znać, co jeszcze zostało.'; },
  async plan(raw: any) {
    await sleep(1200);
    const message = String(raw?.message ?? '');
    if (/error/i.test(message)) return { id: 'bad' } as any;
    const all = agentsOf().filter(a => !a.empty), ids: string[] | null = Array.isArray(raw?.agentIds) ? raw.agentIds : null;
    const targets = (ids ? all.filter(a => ids.includes(a.id)) : all.filter(a => a.group === 'working')).slice(0, 3);
    const deliveries = /\?/.test(message) ? [] : targets.map(a => ({ agentId: a.id, agentName: a.name, prompt: `Dokończ bieżące zadanie i odpowiedz jednym zdaniem: co zostało? Kontekst: ${message}` }));
    const reply = deliveries.length ? `Proponuję zapytać ${deliveries.map(d => d.agentName).join(', ')} o stan prac i wysłać im Twoje polecenie.` : 'Onboarding sklepu sprawdza rejestrację nowego konta, Landing porównuje dwa układy strony, a Przegląd strony ma gotowy raport.';
    return { id: randomUUID(), source: 'model' as const, reply, deliveries, expiresAt: Date.now() + 5 * 60_000 };
  },
  async send(raw: any) {
    await sleep(700);
    const results = agentsOf().filter(a => a.group === 'working').slice(0, 3).map(a => ({ agentId: a.id, agentName: a.name, ok: true, message: 'Delivered to the terminal.' }));
    return { ok: true, results: raw?.planId ? results : [] };
  },
  close() {},
} as unknown as Commander);
const handles: Array<{close():void}> = [];
const sid = (i: number) => `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`;
const agent = (i: number, name: string, group: DockAgent['group']): DockAgent => ({
  id: `p:0:${i}`, sessionId: sid(i), name, group, kind: 'interactive', glyphSvg: '',
  detail: {kind: group === 'working' ? 'doing' : group === 'done' ? 'done' : 'answer', text: group === 'working' ? 'Sprawdza rejestrację nowego konta.' : 'Podsumowanie jest gotowe do przeczytania.'},
  meta: 'Obsidian · przykład', certainty: 'certain', ageMs: 30000, elapsedMs: 180000,
  inPlugin: true, active: i === 1, workflows: [], where: `Obsidian · terminal ${i}`,
  verdict: null, judging: false, empty: false, nudge: null, lastNudge: null,
  activity: (i % 3 === 1 ? [1780,1310,1292,810,588,311,220,180,132,81,53,28,24,11,4] : i % 3 === 2 ? [1600,1560,900,730,420,415,210,122,119,77,62,12] : [1700,1690,1240,1110,850,840,620,510,460]).map(sec => started-sec*1000),
  errors: [], feed: [{at:started-90000,text:'Read · onboarding.test.ts'},{at:started-40000,text:'Edit · registration.ts'},{at:started-8000,text:'Bash · npm run test:onboarding'}], request: null,
});
/** A session last seen ageMs ago (its activity and feed that old too): the lanes keep it only inside their time window (3 h or today). */
const aged = (i: number, name: string, group: DockAgent['group'], ageMs: number, extra: Partial<DockAgent> = {}): DockAgent => ({
  ...agent(i, name, group), ageMs, elapsedMs: null, active: false, lastActive: started - ageMs,
  activity: [started - ageMs - 240000, started - ageMs - 60000, started - ageMs],
  feed: [{at: started - ageMs, text: 'Edit · notes.md'}],
  detail: group === 'done' ? {kind: 'done', text: 'Zadanie zakończone.'} : group === 'terminal' ? {kind: 'shell', text: 'zsh'} : {kind: 'answer', text: 'Czeka na kolejne polecenie.'},
  ...extra,
});
const H = 3600000, D = 24 * H;
// "today" but outside the last 3 h: about 5 h ago, never before local midnight (before 03:50 there is no such moment; it then falls on 3.5 h, yesterday)
const todayAge = Math.max(3.5 * H, Math.min(5 * H, started - new Date(started).setHours(0, 0, 0, 0) - 20 * 60000));
for (let n=0;n<scenarios.length;n++) {
  const scenario=scenarios[n], port=47931+n;
  let agents=[agent(1,'Onboarding sklepu', 'working'),agent(2,'Landing', 'working'),agent(3,'Przegląd strony', 'done'),agent(4,'Dokumentacja', 'working')];
  agents[1].detail={kind:'doing',text:'Porównuje dwa układy strony.'};
  agents[2].detail={kind:'done',text:'Raport z przeglądu jest gotowy.'};
  agents[3].detail={kind:'doing',text:'Opisuje uruchomienie nowej integracji.'};
  let master={judge:false,nudges:false};
  // in-memory look settings per scenario (theme, accent, watermark, companion…) so every look renders in the preview; nothing is persisted
  let settings:DockBoardSettings={...DOCK_SETTINGS_DEFAULTS,list:{...DOCK_SETTINGS_DEFAULTS.list}};
  let online=true;
  const commander=fakeCommander(()=>agents);
  if (scenario==='quiet') agents=agents.map(a=>({...a,group:'done' as const,detail:{kind:'done' as const,text:'Zmiany sprawdzone. Testy zakończone.'},verdict:'done_verified'}));
  // overview: fourteen agents — more lanes than the home screen holds, so its scroll (a drag, or the module's wheel) has somewhere to go
  if (scenario==='overview') agents.push(...Array.from({length:10},(_,i)=>agent(i+5,`Zadanie ${i+1}`,i%2?'idle':'working')));
  // monitor and overview: fresh quiet sessions (inside the 3 h window) next to old ones (days) that the lanes must drop; one done
  // session is "today" only (about 5 h ago), one closed session lives in the list alone
  if (scenario==='monitor') agents.push(
    aged(21, 'Notatki ze spotkania', 'idle', 40 * 60000),
    aged(22, 'Raport tygodniowy', 'done', 2 * H),
    aged(23, 'Migracja bazy', 'done', todayAge),
    aged(24, 'Transkrypcja nagrań', 'idle', 3 * D),
    aged(25, 'Porządki w repo', 'idle', 13 * D),
    aged(26, 'Eksport zdjęć', 'idle', 14 * D),
    aged(27, 'zsh · Desktop', 'terminal', 2 * D, {kind: 'terminal'}),
    aged(28, 'Szkic notatki', 'idle', 2 * D, {closed: true, closedAt: started - 2 * D, resumable: true}));
  if (scenario==='overview') agents.push(
    aged(31, 'Stary przegląd PR', 'idle', 3 * D),
    aged(32, 'Porządki w repo', 'idle', 13 * D),
    aged(33, 'Migracja bazy', 'done', todayAge),
    aged(34, 'zsh · Desktop', 'terminal', 2 * D, {kind: 'terminal'}));
  if (scenario==='nudge') {agents[0].group='needs';agents[0].nudge={text:'kontynuuj',fireAt:started+90000};master.nudges=true;}
  if (scenario==='offline' || scenario==='recovered') {
    online=scenario==='recovered';
    agents[0]={...agents[0],group:'needs',networkError:true,errors:[started-20000],detail:{kind:'error',text:'Połączenie z Claude zostało przerwane.'},canRetry:online};
    agents[1]={...agents[1],group:'needs',networkError:true,errors:[started-15000],detail:{kind:'error',text:'Błąd połączenia. Sesja zatrzymana.'},canRetry:online};
  }
  const handle=await startDockServer(port,{
    listAgents:()=>agents,
    focusAgent:()=> 'elsewhere',
    master:()=>master,
    setMaster:async patch=>(master={...master,...patch}),
    settings:()=>settings,
    setSettings:async patch=>(settings=applyDockSettingsPatch(settings,patch)),
    commander:()=>commander,
    nudgeAction:(id,action)=>{const a=agents.find(a=>a.id===id);if(!a?.nudge)return false;a.nudge=null;if(action==='now')a.group='working';return true;},
    connection:(rows)=>({online,target:'api.anthropic.com',checkedAt:Date.now(),outages:online?[]:[{from:started-25000,to:null}],stalled:rows.filter(a=>a.networkError).map(a=>a.id)}),
    retryAgents:async ids=>({ok:online,results:ids.map(id=>{ const a=agents.find(a=>a.id===id); if(online&&a) {a.networkError=false;a.canRetry=false;a.group='working';a.detail={kind:'doing',text:'Wznowienie odebrane w izolowanym teście.'};} return {id,ok:online,...(!online?{error:'Brak połączenia z API.'}:{})};})}),
  });
  handles.push(handle);
  if(scenario==='ask' || scenario==='approve') {agents[0].name='Landing';agents[1].name='Integracja';}
  const common={session_id:sid(1),cwd:'/preview/tablica-agentow',bridge_request_id:randomUUID(),bridge_sent_at:Date.now(),tool_use_id:'preview-'+scenario};
  let hook:object|null=null;
  if(scenario==='approve')hook={...common,hook_event_name:'PermissionRequest',tool_name:'Edit',tool_input:{file_path:'src/layout.ts',old_string:'columns: 2,\nshowGallery: false,',new_string:'columns: 1,\nshowGallery: true,'}};
  if(scenario==='ask')hook={...common,hook_event_name:'PermissionRequest',tool_name:'AskUserQuestion',tool_input:{questions:[{question:'Którą wersję strony pokazać?',header:'Landing',multiSelect:false,options:[{label:'Wariant A',description:'Jedna kolumna, krótkie sekcje'},{label:'Wariant B',description:'Dwie kolumny ze zrzutami'},{label:'Porównanie obu wersji',description:'Oba warianty obok siebie'}]}]}};
  if(scenario==='plan')hook={...common,hook_event_name:'PermissionRequest',tool_name:'ExitPlanMode',tool_input:{plan:'# Plan tablicy\n\n1. Pulse z prawdziwych zdarzeń transkryptu.\n2. Jedna decyzja w focusie.\n3. Równe, duże wiersze odpowiedzi.\n4. Test rozdzielczości 720 × 720 i 390 px.\n\n## Sprawdzenie\n\nPrzetestować zgody, pytania i wygasłe żądania.',planFilePath:'/preview/plan.md'}};
  // Demo keeps a synthetic viewer present (banners); since S0 decisions are held without one.
  await fetch(`http://127.0.0.1:${port}/api/agents`);
  setInterval(()=>void fetch(`http://127.0.0.1:${port}/api/agents`).catch(()=>{}),5000).unref();
  const askHook=(body:object,idx:number)=>void fetch(`http://127.0.0.1:${port}/api/hooks/request`,{method:'POST',headers:{'Content-Type':'application/json','X-MC-Dock':'1'},body:JSON.stringify(body)}).then(async r=>{
    const answer=await r.json();
    if(r.ok && Object.keys(answer).length) {agents[idx].group='working';agents[idx].detail={kind:'doing',text:'Decyzja została odebrana w izolowanym teście.'};}
  }).catch(()=>{});
  if(hook) askHook(hook,0);
  // ask: a second agent asks right behind the first — a long two-part question (the overlay shows "+1 waiting", then the long text scrolls)
  if(scenario==='ask') askHook({...common,session_id:sid(2),bridge_request_id:randomUUID(),tool_use_id:'preview-ask-long',hook_event_name:'PermissionRequest',tool_name:'AskUserQuestion',tool_input:{questions:[
    {question:'Integracja z systemem płatności zwraca dwa różne identyfikatory zamówienia: jeden w odpowiedzi na utworzenie zamówienia, drugi w powiadomieniu o potwierdzeniu. W bazie mamy dziś jedno pole na identyfikator. Czy mam dodać drugą kolumnę i zapisywać oba, czy używać wyłącznie identyfikatora z odpowiedzi na utworzenie i ignorować powiadomienie, dopóki dostawca nie potwierdzi, który z nich jest kanoniczny? Druga kolumna oznacza migrację bazy we wszystkich sklepach, a ignorowanie powiadomienia może gubić anulowania zamówień.',header:'Integracja',multiSelect:false,options:[
      {label:'Dwie kolumny, oba identyfikatory',description:'Migracja bazy we wszystkich sklepach, pełna historia dopasowań'},
      {label:'Tylko identyfikator z utworzenia',description:'Bez migracji; powiadomienia o potwierdzeniu pomijane do wyjaśnienia'},
      {label:'Mapa dopasowań w osobnej tabeli',description:'Nowa tabela zamiast zmiany istniejącej; dopasowanie po kwocie i godzinie'},
      {label:'Zapytać dostawcę i wstrzymać prace',description:'Zadanie czeka na odpowiedź, reszta integracji idzie dalej'}]},
    {question:'Czy uruchomić migrację od razu po wdrożeniu?',multiSelect:false,options:[{label:'Tak, od razu'},{label:'Nie, po testach na jednym sklepie'}]}]}},1);
  console.log(`${scenario}: http://127.0.0.1:${port}/?preview=1`);
}
const stop=()=>{handles.forEach(h=>h.close());process.exit(0);};
process.on('SIGINT',stop);process.on('SIGTERM',stop);
