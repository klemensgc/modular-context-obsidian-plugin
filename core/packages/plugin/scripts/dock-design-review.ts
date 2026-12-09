/** Local, synthetic design review. Bundle with esbuild, then run the bundle with Node. */
import { createServer } from "node:http";
import { DOCK_PAGE_HTML, getDockAsset, type DockAgent, type DockRequest } from "@mc/daemon";

const PORT = 47930;
const modes = ["glauka", "monitor", "ask", "approve"] as const;
const galleryModes: Mode[] = ["glauka", "ask", "approve"];
type Mode = typeof modes[number];
const labels: Record<Mode, string> = { glauka: "Glauka", monitor: "Praca", ask: "Pytanie", approve: "Zgoda" };
const escapeHtml = (value: string) => value.replace(/[&<>"']/g, c => ({
  "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
})[c]!);

function fixture(mode: Mode) {
  const now = Date.now();
  // Deliberately authored, uneven sample activity. These are not real sessions or transcripts.
  const histories = [
    [1728, 1640, 1627, 1482, 1370, 1186, 1118, 905, 874, 712, 680, 491, 386, 308, 296, 221, 179, 142, 117, 86, 71, 43, 31, 17, 5],
    [1691, 1577, 1552, 1406, 1275, 1083, 1018, 844, 702, 516, 349, 270, 221, 196, 154, 129, 112],
    [1464, 1421, 1409, 1210, 1173, 986, 801, 765, 536, 411, 319, 285, 188, 126, 97, 74],
    [1739, 1704, 1633, 1589, 1438, 1388, 1211, 1164, 983, 906, 744, 692, 593, 487],
  ];
  const names = ["Onboarding sklepu", "Landing", "Przegląd strony", "Dokumentacja"];
  const details = ["Sprawdza formularz rejestracji.", "Porównuje warianty strony.", "Sprawdza czytelność strony.", "Instrukcja jest gotowa do przeglądu."];
  const agents: DockAgent[] = names.map((name, i) => ({
    id: `p:0:${i + 1}`, sessionId: `sample-agent-${i + 1}`, name,
    group: i === 3 ? "done" : "working", kind: "interactive", glyphSvg: "",
    detail: { kind: i === 3 ? "done" : "doing", text: details[i] },
    meta: "Dane przykładowe", certainty: "certain", ageMs: histories[i].at(-1)! * 1000,
    elapsedMs: (24 - i * 3) * 60000, inPlugin: true, active: i === 0,
    workflows: [], where: `Przykład · agent ${String(i + 1).padStart(2, "0")}`,
    verdict: null, judging: false, empty: false, nudge: null, lastNudge: null,
    request: null, canRetry: false, errors: [], activity: histories[i].map(seconds => now - seconds * 1000),
    feed: [],
  }));
  agents[0].feed = [
    { at: now - 117000, text: "Przeczytał opis procesu rejestracji" },
    { at: now - 71000, text: "Uprościł formularz nowego konta" },
    { at: now - 31000, text: "Sprawdził komunikaty o błędach" },
    { at: now - 5000, text: "Uruchomił test rejestracji" },
  ];
  const question: DockRequest = {
    id: "sample-question", type: "question", via: "hook", tool: "AskUserQuestion",
    summary: "Który wariant pokazać jako pierwszy?",
    questions: [{ question: "Który wariant pokazać jako pierwszy?", header: "Kolejność wariantów", multiSelect: false,
      options: [{ label: "Wariant A" }, { label: "Wariant B" }, { label: "Oba obok siebie" }] }],
  };
  const permission: DockRequest = {
    id: "sample-permission", type: "permission", via: "hook", tool: "Edit",
    summary: "Uprościć nagłówek strony?",
    diff: { file: "src/landing/header.tsx", added: 2, removed: 2,
      preview: '-<h1>Witaj w Acme</h1>\n-<Button>Dowiedz się więcej</Button>\n+<h1>Prościej. Szybciej.</h1>\n+<Button>Zobacz, jak to działa</Button>' },
  };
  const index = mode === "ask" ? 1 : mode === "approve" ? 2 : 0;
  if (mode === "ask" || mode === "approve") {
    agents[index].group = "needs";
    agents[index].request = mode === "ask" ? question : permission;
    agents[index].detail = { kind: mode === "ask" ? "answer" : "confirm", text: agents[index].request!.summary };
  }
  agents.forEach(a => { a.canPrompt = !a.request; });
  return { demo: true, now, agents, main: agents[index].id, commander: { name: "Glauka", plannerAvailable: true, directAvailable: true, transcription: false, maxMessageChars: 4000, maxTargets: 8 }, master: { judge: false, nudges: false },
    net: { online: true, checkedAt: now, outages: [], stalled: [] } };
}

function prototype(mode: Mode) {
  const data = JSON.stringify(fixture(mode)).replace(/</g, "\\u003c");
  const mock = `<script>
  (function () {
    const sample = ${data};
    const baseTime = sample.now, plans = new Map();
    let nextPlan = 1;
    const reply = (body, status = 200) => Promise.resolve(new Response(JSON.stringify(body), {
      status, headers: { "Content-Type": "application/json" }
    }));
    document.title = ${JSON.stringify(labels[mode] + " · dane przykładowe")};
    window.SpeechRecognition = window.webkitSpeechRecognition = window.MediaRecorder = undefined;
    if (navigator.mediaDevices) navigator.mediaDevices.getUserMedia = () => Promise.reject(new Error("Mikrofon jest wyłączony w podglądzie."));
    window.fetch = function (input, init = {}) {
      const path = new URL(typeof input === "string" ? input : input.url, "http://127.0.0.1:${PORT}").pathname;
      const method = (init.method || "GET").toUpperCase();
      if (path === "/api/agents" && method === "GET") {
        const data = JSON.parse(JSON.stringify(sample)), shift = Date.now() - baseTime;
        data.now += shift; data.net.checkedAt += shift;
        data.agents.forEach(a => {
          a.activity = a.activity.map(at => at + shift);
          a.feed.forEach(event => { event.at += shift; });
        });
        return reply(data);
      }
      let body = {};
      try { body = JSON.parse(init.body || "{}"); } catch (_) { return reply({ ok: false }, 400); }
      if (method === "POST" && path === "/api/respond") {
        const target = sample.agents.find(a => a.id === body.id && a.request && a.request.id === body.requestId);
        if (!target) return reply({ ok: false, error: "Przykładowa decyzja została już obsłużona." }, 409);
        target.request = null; target.group = "working"; target.ageMs = 0; target.canPrompt = true;
        target.detail = { kind: "doing", text: "Przykładowa decyzja odebrana. Kontynuuje pracę." };
        target.activity.push(baseTime);
        return reply({ ok: true });
      }
      if (method === "POST" && path === "/api/commander/plan") {
        const message = typeof body.message === "string" ? body.message.trim() : "";
        const direct = body.mode === "direct", ids = body.agentIds;
        if (!message || message.length > 4000 || (body.mode && !["model", "direct"].includes(body.mode))) return reply({ ok: false, error: "Wpisz wiadomość do 4000 znaków." }, 400);
        if (ids !== undefined && (!Array.isArray(ids) || ids.length > 8 || ids.some(id => typeof id !== "string"))) return reply({ ok: false, error: "Nieprawidłowa lista odbiorców." }, 400);
        if (direct && !ids?.length) return reply({ ok: false, error: "Wybierz odbiorców wiadomości." }, 400);
        let targets = sample.agents.filter(a => a.canPrompt && (!ids?.length || ids.includes(a.id)));
        if (!ids?.length) {
          const relevant = targets.filter(a => a.name === "Landing" ? /landing|wariant/i.test(message) : a.name === "Przegląd strony" ? /stron|przegląd/i.test(message) : a.name === "Dokumentacja" ? /dokument|instrukcj/i.test(message) : /onboarding|rejestracj|sklep/i.test(message));
          targets = relevant.length ? relevant : targets.slice(0, 2);
        }
        if (!targets.length || (ids?.length && ids.some(id => !targets.some(a => a.id === id)))) return reply({ ok: false, error: "Wybrana przykładowa sesja nie przyjmuje wiadomości." }, 409);
        const plan = { id: "sample-plan-" + nextPlan++, source: direct ? "direct" : "model", reply: "Przykładowy plan dla " + targets.length + " sesji. Żaden prawdziwy terminal nie otrzyma wiadomości.", deliveries: targets.map(a => ({ agentId: a.id, agentName: a.name, prompt: message })), expiresAt: Date.now() + 120000 };
        plans.set(plan.id, plan);
        return reply({ ok: true, plan });
      }
      if (method === "POST" && path === "/api/commander/send") {
        const plan = plans.get(body.planId);
        if (!plan || plan.expiresAt < Date.now()) return reply({ ok: false, error: "Przykładowy plan wygasł lub został już wysłany." }, 409);
        plans.delete(plan.id);
        const results = plan.deliveries.map(d => {
          const target = sample.agents.find(a => a.id === d.agentId);
          if (!target?.canPrompt) return { agentId: d.agentId, agentName: d.agentName, ok: false, message: "Przykładowa sesja jest niedostępna." };
          target.group = "working"; target.ageMs = 0; target.activity.push(baseTime);
          target.detail = { kind: "doing", text: "Podgląd: otrzymał wiadomość od Glauki." };
          target.feed.push({ at: baseTime, text: "Przykładowa wiadomość: " + d.prompt });
          return { agentId: d.agentId, agentName: d.agentName, ok: true, message: "Podgląd: fikcyjna sesja przyjęła wiadomość." };
        });
        return reply({ ok: results.every(r => r.ok), results });
      }
      if (method === "POST" && path === "/api/focus") return reply({ ok: true, result: "preview" });
      if (method === "POST" && path === "/api/master") {
        sample.master.nudges = body.nudges === true;
        return reply({ ok: true, master: sample.master });
      }
      return reply({ ok: false, error: "Ta akcja nie jest częścią lokalnego podglądu." }, 404);
    };
  })();
  </script>`;
  // Only this preview selects a fixed scenario; the production file stays unchanged.
  const page = DOCK_PAGE_HTML.replaceAll("new URLSearchParams(location.search)", 'new URLSearchParams("preview=1&view=' + (mode === "glauka" ? "glauka" : "board") + '")');
  return page.replace("</head>", '<meta http-equiv="Content-Security-Policy" content="connect-src \'none\'">\n</head>')
    .replace(/<script\b/i, () => mock + "\n<script");
}

function gallery() {
  const panels = galleryModes.map(mode => `<section>
    <h2>${labels[mode]}</h2>
    <div class="screen"><iframe title="${labels[mode]} — dane przykładowe" sandbox="allow-scripts" srcdoc="${escapeHtml(prototype(mode))}"></iframe></div>
    <a href="/${mode}" target="_blank" rel="noopener">Otwórz 720 × 720</a>
  </section>`).join("");
  return `<!doctype html><html lang="pl"><head><meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1"><title>Glauka · tablica agentów</title>
  <style>
    *{box-sizing:border-box}body{margin:0;background:#0b0e10;color:#f1f1ec;font-family:system-ui,-apple-system,sans-serif}
    main{max-width:1680px;margin:0 auto;padding:36px 48px 32px}.eyebrow{margin:10px 0 36px;color:#7c858b;font:400 14px/22px system-ui,-apple-system,sans-serif}
    h1{margin:0;font-size:32px;font-weight:500;line-height:1.2;letter-spacing:-.025em}
    .gallery{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:24px}section{min-width:0}
    h2{margin:0 0 16px;font-size:20px;font-weight:500;letter-spacing:-.015em;color:#aab1b5}
    .screen{position:relative;width:100%;aspect-ratio:1;overflow:hidden;outline:1px solid #22282c;background:#111315}
    iframe{position:absolute;top:0;left:0;width:720px;height:720px;border:0;transform:scale(var(--scale,0.5));transform-origin:0 0}
    a{display:inline-block;margin-top:20px;color:#8f999f;font-size:14px;text-decoration:none;border-bottom:1px solid #353e44;padding-bottom:5px}a:hover{color:#fff}
    footer{margin-top:36px;padding-top:16px;border-top:1px solid #20272b;color:#737e85;font:400 13px/22px system-ui,-apple-system,sans-serif}
    @media(max-width:960px){main{padding:28px 24px}.gallery{grid-template-columns:1fr;gap:40px;max-width:720px;margin:auto}.eyebrow{margin-bottom:28px}footer{max-width:720px;margin:40px auto 0}}
  </style></head><body><main>
  <h1>Glauka · tablica agentów</h1>
  <p class="eyebrow">Nowy układ · 720 × 720 · dane przykładowe</p>
  <div class="gallery">${panels}</div>
  <footer>Lokalny podgląd interaktywny. Wszystkie sesje, odpowiedzi Glauki i wysyłki są fikcyjne. <a href="/monitor" target="_blank" rel="noopener">Monitor agentów</a></footer>
  </main><script>
    const resize = new ResizeObserver(entries => entries.forEach(entry => entry.target.style.setProperty("--scale", entry.contentRect.width / 720)));
    document.querySelectorAll(".screen").forEach(screen => resize.observe(screen));
  </script></body></html>`;
}

const server = createServer((req, res) => {
  const path = new URL(req.url || "/", `http://127.0.0.1:${PORT}`).pathname;
  const asset = req.method === "GET" ? getDockAsset(path) : null;
  if (asset) {
    res.writeHead(200, { "Content-Type": asset.contentType, "Cache-Control": "no-store", "Access-Control-Allow-Origin": "*", "Cross-Origin-Resource-Policy": "cross-origin" }).end(asset.body);
    return;
  }
  const mode = (path === "/mars" ? "glauka" : path.slice(1)) as Mode;
  if (req.method !== "GET" || (path !== "/" && !modes.includes(mode))) {
    res.writeHead(404, { "Content-Type": "text/plain; charset=utf-8" }).end("Nie znaleziono.");
    return;
  }
  res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
  res.end(path === "/" ? gallery() : prototype(mode));
});
server.listen(PORT, "127.0.0.1", () => console.log(`Design review: http://127.0.0.1:${PORT}`));
const stop = () => { server.close(); server.closeAllConnections(); };
process.once("SIGINT", stop);
process.once("SIGTERM", stop);
