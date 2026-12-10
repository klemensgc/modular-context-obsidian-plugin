// Glauka-pet — sterownik (R3 W2, G1 + UI superagenta A1; kontrakt R3 §11): jedyny pisarz stanu peta
// i tras superagenta. Dane wyłącznie z mostka W1 → W2 (`WidgetR3Bridge.onSnapshotData`, surowe bajty
// `GET /api/agents?monitor=1`) — zero własnego odpytywania demona poza jednorazowym pobraniem arkusza (`/api/pets`,
// `/assets/pet/glauka/sheet`) i trasami po kliknięciu. Kierunek A (WP-MINIMAL-A §4.9, §7, §8): do W1 oddaje przez
// mostek `petActive`, `autoRings`, pole `superagent` (W1 rysuje z niego jedną linię), notki superagenta (linia, nie
// dymek), akcje linii superagenta, stan i przełączenie „Auto” (menu prawego kliku), „Talk to Glauka” (przywołanie:
// sowa + od razu kapsuła) i `conversationOpen`. Glauka w rozmowie nigdy nie wysyła sama (propozycje czekają na klik).
// WP-GLAUKA-ROZMOWA §7, §9 (paczka A): wątek rozmowy (`conversationId`, 8 wymian, 20 min), `say` czytane głosem
// (`WidgetVoice.speakGlauka`: ElevenLabs / Mac / cisza), nasłuch po odpowiedzi (FOLLOW: koniec mowy + 400 ms, 6 s,
// bezpieczniki pętli), akcje z `suggestions` (open/follow/answer/send/stop/ask; zgoda słowem z odliczaniem 3 s),
// `POST /api/glauka/did` po akcji, naprawa klik-stop garbu (klik w okno widgetu nie zamyka rozmowy), dymek gaśnie
// sam dopiero po 2 min bez kursora (nigdy w trakcie mowy, nasłuchu ani odliczania).
// Autopilot etap 1 (F2-APP, projekt §3): sowa PŁYWA po pulpicie niezależnie od widgetu (`widgetLive` mówi już tylko,
// gdzie jest skorupa do ominięcia i cel upuszczenia), przeciąganie z pamięcią miejsca per układ ekranów
// (`GlaukaFloatPlacement`, `GlaukaFloatMemory`), najechanie = pigułka, prawy klik = menu, chowanie do pasa (Hide,
// upuszczenie na wcięcie, menu, „Hide Glauka” w pasku stanu) z głową i bursztynową kropką w pasie (mostek:
// `glaukaHidden`, `glaukaPending`, `showGlauka`), powrót 0,35 s na ostatnie miejsce.
// Log tylko klasami (K0-32): nigdy tekst rozmowy, celu, promptu ani nazwy agenta. Wątek główny.
import AppKit
import Combine
import CoreAudio
import MOCore
import SwiftUI

final class GlaukaPetController: @unchecked Sendable {   // wyłącznie wątek główny
  static let shared = GlaukaPetController()

  let store = GlaukaPetStore()
  let autoStore = AutoToggleStore()
  /// Akcje superagenta w toku (id decyzji / agenta; „stop”) — drugi klik czeka na wynik pierwszego.
  private var busy: Set<String> = []
  private var clock = SuperagentClock()
  var port: () -> Int = { AppConfig.paths.port }

  private(set) var model = GlaukaPetModel()
  private var panel: GlaukaPetPanel?
  private var snapshot: GlaukaPetSnapshot?
  private var superagent: SuperagentView?
  lazy var client = SuperagentClient(poster: LocalDaemonPoster(port: port()))
  /// Pytanie do Glauki w drodze (zrywa je „esc stop”, Esc, × i „New chat”).
  private var planCancel = DaemonRequestCancel.none
  private var deadline: Timer?
  private var hideWork: DispatchWorkItem?
  private var monitors: [Any] = []
  private var subs = Set<AnyCancellable>()
  private var installed = false
  /// Widget W1 stoi na ekranie (ostatnia ramka skorupy z `onShellFrame` nie była nil).
  private var widgetLive = false
  /// F2-APP: ostatnia ramka od W1 (punkty ekranu, skorupa z zasięgiem rozwinięcia) — dom, strefa omijania i cel
  /// upuszczenia (`GlaukaWidgetZone`).
  private var shellFrame: CGRect?
  /// `layout()` znalazł ekran i ustawił panel przy sowie.
  private var placed = false
  /// Pamięć miejsca (per układ ekranów) i schowania — przeżywa restart.
  private var memory = GlaukaFloatMemory.load()
  /// Lewy dolny róg sowy (punkty ekranu); nil = jeszcze nie policzony.
  private var origin: CGPoint?
  /// Przeciąganie: kursor i sowa na starcie.
  private var dragStart: (mouse: CGPoint, origin: CGPoint)?
  /// Sowa w trakcie przeciągania nad wcięciem (pas podświetla cel: głowa w pasie).
  private var dropHover = false
  /// Lot do pasa / z pasa w toku (panel animuje ramkę).
  private var flying = false
  private var enabled = true
  /// Runda 3: arkusze doradców po id (nil = brak albo błąd walidacji).
  fileprivate var advisorSheets: [String: GlaukaSheet?] = [:]
  private var sheetState = 0   // 0 = nie pobrano, 1 = w toku, 2 = gotowe/porażka (raz na uruchomienie)
  /// Treść (sowa + dymek + kapsuła) w układzie panelu, y w dół.
  private var contentFrame = CGRect.zero
  private var lastNotice: String?
  /// Takt odliczania zgody i życia dymku (250 ms, tylko gdy rozmowa otwarta).
  private var convTicker: Timer?
  private var lastHoverAt: Double = 0
  /// Ogon głośnika przed FOLLOW (400 ms po końcu mowy).
  private var followWork: DispatchWorkItem?
  /// Nagranie kapsuły i wątek, w którym naprawdę wystartowało; tekst spoza tego nagrania albo po „New chat” odpada.
  private var voiceTake = GlaukaVoiceTake()

  // F3-APP (projekt §2 stany 1b–9): pętla ⌥V — skrót, zrzut, linia „patrzy i słucha”, karta szkicu, trasy szkicu.
  let loop = GlaukaLoopState()

  private init() {}

  // MARK: wpięcie

  /// Wpięcie (DesktopWiring). Idempotentne.
  func install() {
    guard !installed else { return }
    installed = true
    let bridge = WidgetR3Bridge.shared
    bridge.onSnapshotData = { [weak self] data in
      let runs = MPRunLine.decode(snapshot: data)
      let apply = { if bridge.mpRuns != runs { bridge.mpRuns = runs } }
      if Thread.isMainThread { apply(); self?.ingest(data) } else { DispatchQueue.main.async { apply(); self?.ingest(data) } }
    }
    bridge.$leftWing
      .removeDuplicates()
      .sink { [weak self] w in DispatchQueue.main.async { self?.leftWingChanged(w) } }
      .store(in: &subs)
    let voice = WidgetVoice.shared
    wireCapsuleVoice(voice)
    voice.$mic
      .sink { [weak self] m in
        DispatchQueue.main.async {
          guard let self else { return }
          // WIDGET-R4: W1 trzyma skorupę i linię „Listening…”, dopóki rozmowa nagrywa (start albo nagranie).
          let rec = WidgetVoice.shared.capsuleTarget && m.state.stopsOnClick && self.store.conversation.isOpen
            && self.store.conversation.phase != .follow
          let heard: String? = rec ? (m.partial ?? "") : nil
          if bridge.glaukaListening != heard { bridge.glaukaListening = heard }
          if !rec, self.widgetRecording, m.state != .idle || !self.store.conversation.isOpen
            || self.store.conversation.phase != .recording {
            // Koniec nagrania z garbu (stop, błąd, anulowanie): sowa wraca na zwykłych zasadach.
            self.widgetRecording = false
            self.apply()
          }
          guard WidgetVoice.shared.capsuleTarget else { return }
          if self.loop.micOwner != nil {
            self.loopHeard(m.partial ?? "", levels: m.levels)
            return
          }
          self.store.levels = m.levels
          if self.store.heard != m.partial { self.store.heard = m.partial }
        }
      }
      .store(in: &subs)
    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                           queue: .main) { [weak self] _ in self?.apply() }
    bridge.superActions = lineActions
    bridge.toggleAuto = { [weak self] id in self?.toggleAuto(id) }
    bridge.talk = { [weak self] in self?.talk() }
    bridge.talkVoice = { [weak self] in self?.talkVoice() }
    bridge.showGlauka = { [weak self] in self?.show() }
    bridge.hideGlauka = { [weak self] in self?.hide() }
    let status = GlaukaStatusToggle.shared
    status.available = { WidgetSettingsStore.app.value.glaukaCharacter }
    status.isHidden = { [weak self] in self?.model.userHidden ?? false }
    status.toggle = { [weak self] in
      guard let self else { return }
      if self.model.userHidden { self.show() } else { self.hide() }
    }
    model.setHidden(memory.hidden, now: nowMs())
    bridge.glaukaHidden = memory.hidden
    installMonitors()
    // Ustawienie „Glauka” (lokalne): wyłączenie chowa postać i zamyka rozmowę od razu.
    enabled = WidgetSettingsStore.app.value.glaukaCharacter
    _ = WidgetSettingsStore.app.observe { [weak self] st in
      DispatchQueue.main.async {
        guard let self, self.enabled != st.glaukaCharacter else { return }
        self.enabled = st.glaukaCharacter
        if !st.glaukaCharacter { self.closeConversation() }
        self.apply()
      }
    }
    installLoop()
    apply()
    log("widget.pet gotowy hidden=\(memory.hidden ? 1 : 0)")
  }

  /// Wyniki nagrania kapsuły z `WidgetVoice` do rozmowy: tekst (tylko z nagrania, które wystartowało w bieżącym
  /// wątku), porażka, koniec po ciszy, „nie słyszę” i koniec mowy Glauki.
  func wireCapsuleVoice(_ voice: WidgetVoice) {
    voice.onCapsuleText = { [weak self] text, rid in
      guard let self else { return }
      if self.loop.micOwner != nil { self.loopMicText(text); return }
      guard self.voiceTake.accept(rid: rid, conversationId: self.store.conversation.conversationId) else {
        log("widget.voice text dropped (other recording or chat)")
        return
      }
      // Galeria 2A: pytanie głosem do wybranego doradcy (głosem odpowiada tylko na pytanie zadane głosem).
      if self.store.perspective != nil, let t = self.store.conversation.isOpen ? self.mutateHandOff(voice: text) : nil {
        self.askAdvisor(message: t, spoken: true); return
      }
      let now = self.nowMs()   // zgoda słowem liczy okno 2 min od odpowiedzi (§6.4)
      self.perform(self.mutateConversation { $0.voiceText(text, now: now) })
    }
    voice.onCapsuleFailed = { [weak self] s in
      if self?.loop.micOwner != nil { self?.loopMicText(nil); return }
      self?.mutateConversation { $0.voiceFailed(s); return [] }
      self?.syncConversationMood()
    }
    voice.onCapsuleEndpoint = { [weak self] d in
      guard self?.loop.micOwner == nil else { return }
      self?.endpoint(d)
    }
    voice.onCapsuleNotHearing = { [weak self] in
      // 3 s bez mowy od startu: zdanie z nazwą mikrofonu, nagranie trwa (projekt §4 w. 5).
      DispatchQueue.main.async {
        guard self?.loop.micOwner == nil else { return }
        log("widget.voice not-hearing")
        let device = GlaukaPetController.inputDeviceName()
        self?.mutateConversation { $0.notHearing(device: device); return [] }
      }
    }
    voice.onGlaukaSpeechEnd = { [weak self] natural in self?.speechEnded(natural: natural) }
  }

  /// Skorupa widgetu z W1 (`WidgetController.onShellFrame`, wpięte w DesktopWiring): ramka = widget stoi na ekranie
  /// z wcięciem, nil = schowany (brak ekranu z wcięciem, `stop()`). O tym, czy pet żyje, decyduje W1 — nie przyjście
  /// migawki: odpytywanie demona trwa też przy schowanym widgecie (zatrzymuje je dopiero `stop()`), więc migawka
  /// sama w sobie nie znaczy, że jest przy czym usiąść.
  func widgetShell(_ shell: CGRect?) {
    guard let shell else { widgetHidden(); return }
    let was = widgetLive
    widgetLive = true
    guard shellFrame != shell || !was else { return }
    shellFrame = shell
    if !was {
      log("widget.pet live")
      if let s = snapshot { superagentChanged(s.superagent, snapshot: s) }
    }
    apply()
  }

  /// Widget schowany albo wyłączony. F2-APP: sowa pływa dalej (nie zależy od widgetu); znika tylko skorupa do
  /// ominięcia i cel upuszczenia. Schowana sowa nie ma wtedy głowy w pasie — wraca przez „Show Glauka” w pasku stanu.
  func widgetHidden() {
    guard widgetLive || shellFrame != nil else { return }
    widgetLive = false
    shellFrame = nil
    dropHover = false
    apply()
  }

  // MARK: migawka

  func ingest(_ data: Data) {
    guard let s = GlaukaPetSnapshot.decode(data) else { return }
    let now = nowMs()
    snapshot = s
    clock = SuperagentClock(daemonNow: s.now, localNowMs: now)
    // Autopilot etap 1 (projekt §4 w. 9): postać żyje według lokalnego ustawienia „Glauka”, nie według komentarzy
    // po zdarzeniach (`s.glauka` z usługi to tylko komentarze).
    enabled = WidgetSettingsStore.app.value.glaukaCharacter
    let events = model.observe(s, now: now, hour: Calendar.current.component(.hour, from: Date()))
    for e in events { log("widget.pet \(GlaukaPetController.eventClass(e))") }
    if sheetState == 0 { loadSheet() }
    loopSnapshot(data)
    superagentChanged(s.superagent, snapshot: s)
    apply()
  }

  static func eventClass(_ e: GlaukaPetEvent) -> String {
    switch e {
    case let .workflowEnd(failed): return "wfend \(failed ? "failed" : "ok")"
    case let .notice(kind, _): return "notice \(kind)"
    case .waiting: return "waiting"
    case .failure: return "failure"
    }
  }

  // MARK: superagent → mostek

  private func superagentChanged(_ v: SuperagentView?, snapshot s: GlaukaPetSnapshot) {
    superagent = v
    let bridge = WidgetR3Bridge.shared
    autoStore.sync(v, now: nowMs())
    if bridge.superagent != v { bridge.superagent = v }
    bridge.autoFor = v == nil ? nil : { [weak self] id in
      WidgetAutoState(available: self?.autoAvailable(id) ?? false, on: self?.autoStore.isOn(id) ?? false)
    }
    guard let v else {
      if !bridge.autoRings.isEmpty { bridge.autoRings = [:] }
      return
    }
    var rings: [String: WidgetAutoRing] = [:]
    for (tab, r) in v.rings(tabOf: { s.tabOf($0) }) { rings[tab] = WidgetAutoRing(fireAt: r.fireAt, startedAt: r.startedAt) }
    if bridge.autoRings != rings { bridge.autoRings = rings }
    // Nowa notka (`notice.id`): linia superagenta przez 4 s, w spoczynku linia samoczynna (W1). Bez dymka sowy.
    if let n = v.notice, n.id != lastNotice, widgetLive {
      lastNotice = n.id
      bridge.superNotice = n
    }
  }

  /// „Auto” w menu: wiersz `p:` z sesją, demon ma superagenta.
  private func autoAvailable(_ id: String) -> Bool {
    superagent != nil && id.hasPrefix("p:") && snapshot?.row(id)?.sessionId?.isEmpty == false
  }

  private var lineActions: SuperagentLineActions {
    SuperagentLineActions(
      stop: { [weak self] in self?.route(.stop, SuperagentCommands.stop(), busy: "stop") { o in
        if case let .ok(j) = o, case let .number(n)? = j["stopped"] { return "Auto stopped for \(Int(n)) agent\(Int(n) == 1 ? "" : "s")." }
        return nil
      } },
      cancel: { [weak self] d in self?.route(.cancel, SuperagentCommands.cancel(decisionId: d), busy: d) { _ in nil } },
      send: { [weak self] d in self?.route(.send, SuperagentCommands.send(decisionId: d), busy: d) { _ in nil } },
      extend: { [weak self] id in self?.route(.extend, SuperagentCommands.extend(id: id), busy: id) { _ in nil } },
      setGoal: { [weak self] id, name in self?.askGoal(id: id, name: name) },
      showLog: { [weak self] in self?.showAllLog() })
  }

  /// Trasa z linii superagenta: drugi klik czeka na wynik; odmowa = zdanie linii superagenta przez 4 s.
  private func route(_ r: SuperagentRoute, _ body: Data, busy key: String,
                     okSentence: @escaping (SuperagentOutcome) -> String?) {
    guard !busy.contains(key) else { return }
    busy.insert(key)
    log("widget.superagent \(r.rawValue.split(separator: "/").last ?? "")")
    client.call(r, body) { [weak self] o in
      DispatchQueue.main.async {
        guard let self else { return }
        self.busy.remove(key)
        if let s = o.sentence ?? okSentence(o) { WidgetR3Bridge.shared.superNote = s }
      }
    }
  }

  /// „Show log…” (menu linii superagenta): dymek sowy z ostatnimi wpisami na 15 s, poza skorupą.
  private func showAllLog() {
    client.fullLog(limit: 200) { [weak self] entries, refusal in
      DispatchQueue.main.async {
        guard let self else { return }
        let lines = SuperagentLog.lines(entries ?? [], limit: 12).map(\.line)
        self.say(lines.isEmpty ? (refusal ?? "No log yet.") : lines.joined(separator: "\n"), ms: 15_000)
      }
    }
  }

  // MARK: przełącznik auto

  func toggleAuto(_ id: String) {
    let on = !autoStore.isOn(id)
    autoStore.override(id, on: on, now: nowMs())
    log("widget.superagent auto \(on ? 1 : 0)")
    client.call(.auto, SuperagentCommands.auto(id: id, on: on)) { [weak self] o in
      DispatchQueue.main.async {
        guard let self else { return }
        switch o {
        case let .refused(s):
          self.autoStore.clear(id)
          WidgetController.shared.showNoteText(s, agentId: id)
        case let .ok(j):
          guard on else { return }
          var state: String?
          var name = self.snapshot?.row(id)?.name ?? ""
          if case let .object(a)? = j["agent"] {
            state = a["state"]?.string
            if let n = a["name"]?.string, !n.isEmpty { name = n }
          }
          if state == nil || state == "needs-goal" { self.askGoal(id: id, name: name.isEmpty ? "this agent" : name) }
        }
      }
    }
  }

  func askGoal(id: String, name: String) {
    let fx = mutateConversation { $0.askGoal(GlaukaGoalTarget(id: id, name: name)) }
    setConversation(true)
    perform(fx)
    apply()
  }

  /// „Talk to Glauka” (menu prawego kliku pasa, MINIMAL-A §8.2): sowa się wysuwa i od razu otwiera kapsułę (faza
  /// wyboru ołówek | fala). Glauka wyłączona albo widget schowany → nic.
  func talk() {
    guard enabled else { return }
    log("widget.pet talk")
    // Rozmowa wywołana wprost wygrywa z kartą agenta, także gdy rozmowa jest już otwarta pod kartą.
    AgentCardStore.shared.close()
    if model.userHidden { show() }
    if blockedByMissingClaude() { return }
    if !store.conversation.isOpen {
      let now = nowMs()
      let fx = mutateConversation { $0.tapOwl(now: now) }
      setConversation(true)
      perform(fx)
    }
    apply()
  }

  /// WIDGET-R4: przycisk Glauki w widgecie — ta sama rozmowa co „Talk to Glauka”, od razu w trybie głosu: zamknięta
  /// rozmowa otwiera się i zaczyna nagranie (fala), nagrywająca kończy i wysyła (dalej zwykła ścieżka: rozpoznanie,
  /// plan, odpowiedź w kapsule sowy). Brak mikrofonu albo zgody → istniejąca notka w kapsule (`voiceFailed`).
  func talkVoice() {
    guard enabled else { return }
    log("widget.pet talk-voice")
    AgentCardStore.shared.close()
    if model.userHidden { show() }
    if blockedByMissingClaude() { return }
    if store.conversation.phase != .recording { widgetRecording = true }
    if !store.conversation.isOpen {
      let now = nowMs()
      let fx = mutateConversation { $0.tapOwl(now: now) }
      setConversation(true)
      perform(fx)
    }
    switch store.conversation.phase {
    case .choose, .typing, .reply, .recording, .follow:
      // Klik-stop (§9 P0): drugi klik w garb kończy TO nagranie i wysyła; klik w trakcie FOLLOW = zwykłe nagranie.
      if store.conversation.phase == .follow { WidgetVoice.shared.promoteCapsuleEndpoint(); widgetRecording = false }
      log("widget.pet hump \(store.conversation.phase == .recording ? "stop" : "start")")
      perform(mutateConversation { $0.wave() })
    default:
      break
    }
    syncConversationMood()
    apply()
  }

  /// Skorupa widgetu rozwinięta z listą (F2-APP: pływającej sowy nie chowa; ramkę skorupy omija `layout()`).
  func shellExpanded(_ on: Bool) {
    guard model.shellExpanded != on else { return }
    model.setShellExpanded(on, now: nowMs())
    apply()
  }

  private func setConversation(_ open: Bool) {
    model.setConversation(open, now: nowMs())
    let bridge = WidgetR3Bridge.shared
    if bridge.conversationOpen != open { bridge.conversationOpen = open }
  }

  // MARK: rozmowa

  /// Odpowiedź planu (pytanie albo odczyt pliku po stuknięciu): rozmowa, szkic z odpowiedzi albo zdanie błędu. Odpowiedź
  /// przerwanego pytania (inny numer) nie trafia do rozmowy ani do karty.
  private func planArrived(_ r: Result<GlaukaPlanReply, CommanderFailure>, ticket: Int) {
    guard store.conversation.ticket == ticket else {
      // Pytanie przerwane, a usługa zdążyła założyć szkic: nikt go nie zobaczy, więc nie może blokować następnych.
      if case let .success(reply) = r {
        let fx = cardStore.card.skipped(reply)
        if !fx.isEmpty { log("glauka.draft skipped-reply n=\(fx.count)") }
        for e in fx { cardEffect(e) }
      }
      return
    }
    switch r {
    case let .success(reply):
      let now = nowMs()
      let lang = WidgetVoice.shared.speech.language
      log("widget.pet reply \(reply.glauka == nil ? "legacy" : "glauka s=\(reply.glauka!.suggestions.count) l=\(reply.glauka!.links.count)")")
      perform(mutateConversation {
        $0.planned(reply, name: { self.snapshot?.row($0)?.name }, now: now, fallbackLang: lang)
      })
      // Prompt z odpowiedzi: ta sama karta szkicu co Look i „Draft this with Glauka”. Szkic z odpowiedzi
      // (`fromReply`) nie zabiera klawiatury; wysyła klik w Send albo Enter po kliknięciu karty.
      if let d = reply.glauka?.draft {
        log("glauka.draft ready origin=talk rows=\(d.rows.count) to=\(d.to == nil ? 0 : 1)")
        cardDo { $0.received(d, now: $1) }
      } else if reply.glauka?.heldPrompt != nil {
        // Prompt czeka w kolejce za szkicem pod wcięciem: karta dostaje liczbę czekających („+1 waiting”), a gdy nie
        // pokazuje szkicu, który trzyma usługa, pokazuje go jako odłożony (linia z Open), żeby zdanie o kolejce nie
        // mówiło o czymś niewidocznym.
        loop.client.get { [weak self] g in
          DispatchQueue.main.async {
            guard let self, case let .success(found?) = g else { return }
            self.cardDo { card, now in
              if card.queueSeen(found, now: now) { log("glauka.draft queue seen waiting=\(found.waiting)") }
              return []
            }
          }
        }
      }
    case let .failure(f):
      Telemetry.noteError(site: .glaukaPlan, class: Telemetry.errorClass(f))
      log("widget.pet failure \(f)")
      perform(mutateConversation { $0.planFailed(GlaukaSentences.askFailure(f)) })
    }
    syncConversationMood()
  }

  private var actions: GlaukaPetActions {
    GlaukaPetActions(
      togglePerspectiveMenu: { [weak self] in self?.togglePerspectiveMenu() },
      pencil: { [weak self] in self?.perform(self?.mutateConversation { $0.pencil() } ?? []) },
      wave: { [weak self] in
        guard let self else { return }
        if self.store.conversation.phase == .follow { WidgetVoice.shared.promoteCapsuleEndpoint() }
        self.perform(self.mutateConversation { $0.wave() })
      },
      submit: { [weak self] in
        guard let self else { return }
        // Galeria 2A: z wybranym doradcą pytanie (puste = domyślne) idzie do niego, nie do Glauki.
        if self.store.perspective != nil, self.store.conversation.phase == .typing {
          self.askAdvisorFromField(); return
        }
        let now = self.nowMs()
        self.perform(self.mutateConversation { $0.submit(now: now) })
      },
      setDraft: { [weak self] t in
        guard let self else { return }
        let p = self.store.conversation.phase
        if p == .recording || p == .follow, !t.isEmpty {
          // Pierwszy znak z klawiatury w trakcie nagrania: nagranie skasowane, znak zostaje w polu.
          log("widget.pet typed-cancels-recording")
          self.perform(self.mutateConversation { $0.typedWhileRecording(t) })
        } else {
          self.store.conversation.draft = t
        }
      },
      close: { [weak self] in self?.closeConversation() },
      stop: { [weak self] in
        guard let self else { return }
        log("widget.pet stop")
        self.perform(self.mutateConversation { $0.stop() })
      },
      tapProposal: { [weak self] id in self?.perform(self?.mutateConversation { $0.tapProposal(id) } ?? []) },
      tapSuggestion: { [weak self] id in
        guard let self else { return }
        let now = self.nowMs()
        self.log2("widget.pet suggestion tap")
        self.perform(self.mutateConversation { $0.tapSuggestion(id, now: now) })
      },
      cancelCountdown: { [weak self] in
        self?.mutateConversation { $0.cancelCountdown(); return [] }
        log("widget.pet confirm cancel")
        self?.syncTicker()
      },
      toggleMute: { [weak self] in self?.perform(self?.mutateConversation { $0.toggleMute() } ?? []) },
      newChat: { [weak self] in
        log("widget.pet new-chat")
        self?.perform(self?.mutateConversation { $0.newChat() } ?? [])
      },
      previous: { [weak self] in self?.mutateConversation { $0.showPrevious(); return [] } },
      next: { [weak self] in self?.mutateConversation { $0.showNext(); return [] } },
      toggleLang: { [weak self] in
        self?.mutateConversation { $0.toggleLang(); return [] }
        log("widget.pet lang \(self?.store.conversation.inputLang ?? "-")")
      },
      talk: { [weak self] in self?.speak() },
      type: { [weak self] in self?.typeToGlauka() },
      look: { [weak self] in self?.lookPressed(source: "pill") },
      hide: { [weak self] in self?.hide() },
      openDesk: { GalleryWindow.show() },                          // menu prawego kliku → „Agent Gallery…”
      openGallery: { GlaukaDeskWindow.showAgents() },
      drag: { [weak self] on in self?.drag(on) },
      contentFrame: { [weak self] r in self?.contentFrame = r },
      chooseAdvisor: { [weak self] id in self?.choosePerspective(id, source: "click") },
      backToGlauka: { [weak self] in self?.choosePerspective(Advisor.hostId, source: "back") },
      cylinderTick: { [weak self] t in self?.cylinderTick(t) },
      stepPerspective: { [weak self] d in self?.stepPerspective(d) },
      copyText: { t in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
        log("widget.pet copy held-prompt")
      },
      advice: GlaukaAdviceActions(
        draft: { [weak self] o in self?.draftFromAdvice(o) },
        copy: { o in
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(o.plain, forType: .string)
          log("glauka.advice copy")
        },
        close: { [weak self] in self?.store.advice.dismiss() }),
      askPill: { [weak self] in self?.askAdvisor(message: "", spoken: false) },
      openLink: { link in
        // Odnośnik pod odpowiedzią: okno Agent Gallery na wpisie (zakładka Work); rozmowa zostaje otwarta.
        log("widget.pet open-link \(link.kind.rawValue)")
        GlaukaDeskWindow.showWork(entry: link.kind == .work ? link.entry : nil)
      },
      approveRead: { [weak self] id in
        guard let self else { return }
        let now = self.nowMs()
        self.perform(self.mutateConversation { $0.approveRead(id, now: now) })
      },
      denyRead: { [weak self] id in self?.perform(self?.mutateConversation { $0.denyRead(id) } ?? []) },
      installClaude: { [weak self] in self?.installClaude() })
  }

  private func log2(_ s: String) { log(s) }

  /// Bez Claude Code Glauka nie myśli: zamiast pola albo nagrania dymek „Glauka needs Claude Code…” z „Install
  /// Claude Code”. Nic nie wychodzi do usługi, mikrofon i zrzut ekranu nie startują. true = zatrzymano.
  private func blockedByMissingClaude() -> Bool {
    guard store.needsClaude else { return false }
    if store.conversation.isOpen { closeConversation() }
    WidgetVoice.shared.showNeedsClaude()
    apply()
    return true
  }

  /// „Install Claude Code” z dymka: Set Up na kroku „Connect your agents”.
  private func installClaude() {
    log("glauka.needs-claude install")
    WidgetVoice.shared.dismissBubble()
    HubWindow.show(.connect)
  }

  /// „Type” w pigułce: pole tekstowe od razu, bez mikrofonu.
  private func typeToGlauka() {
    AgentCardStore.shared.close()
    if blockedByMissingClaude() { return }
    let now = nowMs()
    if !store.conversation.isOpen {
      mutateConversation { $0.setInputLang(BoardWebConfig.language); return [] }
      perform(mutateConversation { $0.tapOwl(now: now, listen: false) })
      setConversation(true)
    }
    log("widget.pet type")
    perform(mutateConversation { $0.pencil() })
    apply()
  }

  /// ⌃⌥G (skrót Write): pole pisania przy postaci; przy otwartym polu nic nie zmienia.
  func writeFromHotkey() {
    guard store.visibility != .hidden else { return }
    AgentCardStore.shared.close()
    if store.conversation.isOpen, store.conversation.phase == .typing { return }
    typeToGlauka()
  }

  /// Runda 3 (K2): klik w postać otwiera i zamyka menu perspektyw — także w trakcie nagrania i Look; nic więcej.
  private func togglePerspectiveMenu() {
    log("widget.pet perspective-menu")
    GlaukaOwlAnchor.toggleMenu(picker: store.picker,
                               choose: { [weak self] id in self?.choosePerspective(id, source: "click") },
                               openGallery: { GlaukaDeskWindow.showAgents() })
  }

  /// „Speak”: otwiera rozmowę i zawsze słucha (klik w postać już nie słucha; „Write” nigdy nie słucha).
  private func speak() {
    if blockedByMissingClaude() { return }
    guard !store.conversation.isOpen else {
      // ⌘D / Speak przy otwartym polu: w nagraniu kończy je, w pisaniu i po odpowiedzi zaczyna słuchać.
      switch store.conversation.phase {
      case .recording: perform(mutateConversation { $0.wave() })
      case .typing, .choose, .reply:
        log("widget.pet speak-switch")
        let go = { [weak self] in
          guard let self else { return }
          self.perform(self.mutateConversation { $0.wave() })
          self.apply()
        }
        if !GlaukaDeskPrefs.shared.consentShown { GlaukaPermissionsSheet.ifNeeded(.talk, then: go) } else { go() }
      default: break
      }
      return
    }
    let wasOpen = false
    let listen = true
    // F4: pierwsze Talk (klik, który otwiera mikrofon) pokazuje arkusz zgód raz, potem rusza dalej.
    if listen, !wasOpen, !GlaukaDeskPrefs.shared.consentShown {
      GlaukaPermissionsSheet.ifNeeded(.talk) { [weak self] in self?.openOwl(listen: listen, wasOpen: wasOpen) }
      return
    }
    openOwl(listen: listen, wasOpen: wasOpen)
  }

  private func openOwl(listen: Bool, wasOpen: Bool) {
    AgentCardStore.shared.close()
    let now = nowMs()
    if !wasOpen { mutateConversation { $0.setInputLang(BoardWebConfig.language); return [] } }
    let fx = mutateConversation { $0.tapOwl(now: now, listen: listen) }
    setConversation(store.conversation.isOpen)
    log("widget.pet capsule \(wasOpen ? (store.conversation.isOpen ? "tap" : "close") : "open")\(listen ? " listen" : "")")
    perform(fx)
    apply()
  }

  func closeConversation() {
    guard store.conversation.isOpen else { return }
    followWork?.cancel()
    followWork = nil
    perform(mutateConversation { $0.close() })
    setConversation(false)
    syncTicker()
    apply()
  }

  @discardableResult
  func mutateConversation(_ f: (inout GlaukaConversation) -> [GlaukaCapsuleEffect]) -> [GlaukaCapsuleEffect] {
    var c = store.conversation
    let fx = f(&c)
    store.conversation = c
    return fx
  }

  private func syncConversationMood() {
    let p = store.conversation.phase
    model.conversationMood = p == .recording || p == .follow ? .listening
      : (p == .thinking || p == .transcribing) ? .working : nil
    syncTicker()
    apply()
  }

  // MARK: mowa, nasłuch, odliczanie (WP-GLAUKA-ROZMOWA §6.4, §7)

  /// Mowa odpowiedzi skończona: sama → po 400 ms ogona FOLLOW (gdy wolno), przerwana → nic.
  private func speechEnded(natural: Bool) {
    store.speaking = false
    guard natural, store.conversation.isOpen else { return }
    let keep = WidgetSettingsStore.app.value.keepListening
    let fx = mutateConversation { $0.speechFinished(keepListening: keep) }
    if fx.isEmpty, keep, let r = store.conversation.loop.offReason { log("widget.follow \(r)") }
    perform(fx)
  }

  /// Decyzja `AutoEndpoint` z poziomów nagrania kapsuły.
  private func endpoint(_ d: AutoEndpoint.Decision) {
    switch d {
    case .keep: return
    case .heard:
      guard store.conversation.phase == .follow else { return }
      log("widget.follow speech")
      mutateConversation { $0.followHeard(); return [] }
      syncConversationMood()
    case .stop:
      log("widget.voice auto-stop")
      perform(mutateConversation { $0.silenceStop() })
    case .quiet:
      guard store.conversation.phase == .follow else { return }
      log("widget.follow timeout")
      perform(mutateConversation { $0.followQuiet() })
    }
  }

  /// Takt 250 ms przy otwartej rozmowie: koniec odliczania zgody i życie dymku (2 min bez kursora).
  private func syncTicker() {
    guard store.conversation.isOpen else {
      convTicker?.invalidate()
      convTicker = nil
      return
    }
    store.now = nowMs()
    guard convTicker == nil else { return }
    lastHoverAt = nowMs()
    let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(t, forMode: .common)
    convTicker = t
  }

  private func tick() {
    let now = nowMs()
    store.now = now
    if store.conversation.countdown != nil {
      let fx = mutateConversation { $0.tick(now: now) }
      if !fx.isEmpty { log("widget.pet confirm run") }
      perform(fx)
    }
    if GlaukaBubbleLife.shouldClose(store.conversation, speaking: store.speaking, lastHoverAt: lastHoverAt, now: now) {
      log("widget.pet bubble idle-close")
      closeConversation()
    }
  }

  /// Wykonanie akcji z rozmowy istniejącymi trasami (§5.3), potem zdanie wyniku i `did`.
  private func run(_ s: GlaukaSuggestion) {
    let name = s.agentName ?? s.agentId.flatMap { snapshot?.row($0)?.name } ?? ""
    let lang = store.conversation.lang
    log("widget.pet run \(s.kind.rawValue)")
    let finish: (Bool, String?, String?) -> Void = { [weak self] ok, refusal, label in
      guard let self else { return }
      let sentence = GlaukaSentences.done(s.kind, name: name, ok: ok, lang: lang, refusal: refusal, option: label)
      self.perform(self.mutateConversation { $0.suggestionDone(s.id, ok: ok, sentence: sentence, label: label) })
    }
    let wc = WidgetController.shared
    switch s.kind {
    case .open:
      guard let id = s.agentId else { return finish(false, nil, nil) }
      // „Opened X.” dopiero po wyniku skoku do terminala (wcześniej linia mówiła o sukcesie przed nim)
      wc.focusAgent(id, ackKey: nil) { ok in finish(ok, nil, nil) }
    case .follow:
      guard let id = s.agentId, let c = wc.commands else { return finish(false, nil, nil) }
      c.follow(id: id, on: true) { o in finish(o == .ok, WidgetCommands.text(o), nil) }
    case .answer:
      guard let id = s.agentId, let opt = s.option, let c = wc.commands else { return finish(false, nil, nil) }
      c.answer(agentId: id, options: [opt], requestId: s.requestId) { o in finish(o == .ok, WidgetCommands.text(o), s.label) }
    case .stop:
      guard let id = s.agentId, let c = wc.commands else { return finish(false, nil, nil) }
      c.interrupt(agentId: id) { o in finish(o == .ok, WidgetCommands.text(o), nil) }
    case .send:
      guard let planId = s.planId else { return finish(false, nil, nil) }
      client.sendPlan(planId) { r in
        DispatchQueue.main.async {
          switch r {
          case let .success(reply):
            let ok = reply.ok && reply.results.allSatisfy(\.ok)
            finish(ok, ok ? nil : GlaukaSentences.sent(r, names: [name]), nil)
          case .failure(.expired): finish(false, GlaukaConfirm.expiredSentence, nil)
          case let .failure(f):
            Telemetry.noteError(site: .glaukaPlan, class: Telemetry.errorClass(f))
            finish(false, GlaukaSentences.planFailure(f), nil)
          }
        }
      }
    case .ask:
      break
    }
  }

  func perform(_ effects: [GlaukaCapsuleEffect]) {
    for e in effects {
      switch e {
      case .startRecording, .stopRecording:
        let v = WidgetVoice.shared
        // Nagranie tej rozmowy już się kończy (silnik rozpoznaje): drugi klik czeka na tekst, niczego nie zaczyna.
        if e == .stopRecording, v.capsuleTarget, !v.mic.state.stopsOnClick { break }
        if !v.micClickedForCapsule(lang: store.conversation.inputLang) {
          // Mikrofon nagrywa coś innego (np. odpowiedź do karty) albo jeszcze rozpoznaje poprzednie nagranie: nic nie
          // wystartowało, więc kapsuła wraca do wyboru z jednym zdaniem zamiast pokazywać nagrywanie.
          if e == .startRecording { voiceTake.clear() }
          mutateConversation { $0.voiceFailed("The microphone is busy — finish the other recording first."); return [] }
        } else if e == .startRecording {
          voiceTake.started(rid: v.capsuleRid, conversationId: store.conversation.conversationId)
        }
      case .cancelRecording:
        voiceTake.clear()
        WidgetVoice.shared.cancelCapsuleRecording()
      case let .speak(text, lang):
        let r = WidgetVoice.shared.speakGlauka(text, lang: lang)
        store.speaking = r.engine != .off
        if let n = r.note { mutateConversation { $0.setVoiceNote(n); return [] } }
      case .stopSpeaking:
        followWork?.cancel()
        followWork = nil
        WidgetVoice.shared.stopGlaukaSpeech()
        store.speaking = false
      case .openFollowMic:
        followWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
          guard let self else { return }
          self.followWork = nil
          guard self.mutateConversation({ c in c.followOpened() ? [.startRecording] : [] }).isEmpty == false else { return }
          if WidgetVoice.shared.startFollowForCapsule(lang: self.store.conversation.inputLang) {
            self.voiceTake.started(rid: WidgetVoice.shared.capsuleRid, conversationId: self.store.conversation.conversationId)
            log("widget.follow open")
          } else {
            self.mutateConversation { $0.voiceFailed(""); return [] }
          }
          self.syncConversationMood()
        }
        followWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(AutoEndpoint.speakerTailMs) / 1000, execute: w)
      case let .runSuggestion(s):
        run(s)
      case let .reportDid(d):
        client.did(d)
      case .focusText:
        guard let p = panel else { break }
        p.stageFrontRegardless()
        p.makeKey()
      case .releaseText:
        panel?.releaseKey()
      case .cancelPlan:
        log("widget.pet ask cancelled")
        planCancel.cancel()
        planCancel = .none
      case let .plan(message, aboutId):
        // F3-APP (projekt §2 wejście 5): prośba „tell Docs to…” idzie do szkicu — ta sama karta pod wcięciem.
        if aboutId == nil, loopDraftFromTalk(message) { continue }
        log("widget.pet ask")
        let cid = store.conversation.conversationId
        // Odpowiedź przerwanego pytania (inny numer) nie trafia do rozmowy ani do karty.
        let ticket = store.conversation.ticket
        planCancel.cancel()
        planCancel = client.plan(message, aboutId: aboutId, conversationId: cid, surface: "widget") { [weak self] r in
          DispatchQueue.main.async { self?.planArrived(r, ticket: ticket) }
        }
      case let .readFile(id):
        // Stuknięcie w kartę prośby: usługa czyta zatwierdzony plik i odpowiada na tę samą wiadomość.
        log("widget.pet read-file")
        let ticket = store.conversation.ticket
        planCancel.cancel()
        planCancel = client.readFile(id, conversationId: store.conversation.conversationId) { [weak self] r in
          DispatchQueue.main.async { self?.planArrived(r, ticket: ticket) }
        }
      case let .denyRead(id):
        log("widget.pet read-denied")
        client.denyRead(id, conversationId: store.conversation.conversationId)
      case let .setGoal(agentId, goal):
        log("widget.superagent goal")
        let proposal = store.conversation.busyProposal
        client.call(.goal, SuperagentCommands.goal(id: agentId, goal: goal)) { [weak self] o in
          DispatchQueue.main.async {
            guard let self else { return }
            if let p = proposal {
              self.mutateConversation {
                $0.proposalDone(p, sentence: o.sentence ?? "Auto is on. I'll keep you posted.", ok: o.isOK); return []
              }
            } else {
              self.mutateConversation { $0.goalResult(o); return [] }
              if !o.isOK, self.store.conversation.phase == .typing { self.perform([.focusText]) }
            }
            self.syncConversationMood()
          }
        }
      case let .sendPlan(planId, names):
        log("widget.pet send n=\(names.count)")
        let proposal = store.conversation.busyProposal ?? ""
        client.sendPlan(planId) { [weak self] r in
          DispatchQueue.main.async {
            guard let self else { return }
            // Demon zużywa plan przy każdej odpowiedzi 200 (także częściowej) i przy wygaśnięciu: pigułka znika.
            let consumed: Bool = {
              switch r {
              case .success, .failure(.expired): return true
              default: return false
              }
            }()
            self.mutateConversation {
              $0.proposalDone(proposal, sentence: GlaukaSentences.sent(r, names: names), ok: consumed); return []
            }
          }
        }
      }
    }
    syncConversationMood()
  }

  private func say(_ text: String, ms: Double = GlaukaPetTiming.outMs) {
    model.say(text, now: nowMs(), ms: ms)
    apply()
  }

  // MARK: widok, położenie, mysz

  private func apply() {
    let now = nowMs()
    let bridge = WidgetR3Bridge.shared
    // Głowa w pasie (W1 rysuje śpiącą Glaukę, gdy `petActive` jest fałszem): schowana albo nad celem upuszczenia.
    let head = model.userHidden || dropHover || !enabled
    if bridge.petActive != (enabled && !head) { bridge.petActive = enabled && !head }
    if bridge.glaukaHidden != model.userHidden { bridge.glaukaHidden = model.userHidden }
    let pend = enabled && model.userHidden && model.pending
    if bridge.glaukaPending != pend { bridge.glaukaPending = pend }
    if bridge.glaukaDropTarget != dropHover { bridge.glaukaDropTarget = dropHover }
    ensurePanel()
    if !flying { placed = layout() }
    let vis = currentVisibility
    let mood = model.mood(now: now)
    if store.mood != mood { store.mood = mood }
    if store.bubble != model.bubble { store.bubble = model.bubble }
    if vis != .hidden {
      hideWork?.cancel()
      hideWork = nil
      if panel?.isVisible == false {
        // Okno najpierw na ekran przezroczyste, pojawienie się w następnej klatce (inaczej pierwsze rysowanie zjada
        // animację).
        store.visibility = .hidden
        panel?.stageFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
          guard let self else { return }
          let v = self.currentVisibility
          if self.store.visibility != v { self.store.visibility = v }
        }
      } else if store.visibility != vis {
        store.visibility = vis
      }
    } else if store.visibility != vis {
      store.visibility = vis
    }
    if vis == .hidden, panel?.isVisible == true, hideWork == nil, !flying {
      // Po zgaśnięciu panel znika (zero rysowania w spoczynku).
      let w = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.hideWork = nil
        if self.store.visibility == .hidden { self.panel?.releaseKey(); self.panel?.orderOut(nil) }
      }
      hideWork = w
      DispatchQueue.main.asyncAfter(deadline: .now() + GlaukaPetTiming.slideIn + 0.05, execute: w)
    }
    scheduleDeadline(now: now)
  }

  /// Nagranie zaczęte z garbu widgetu — jeden widok jednego nagrania: sowa
  /// z kapsułą czeka schowana, aż nagranie się skończy (odpowiedź przychodzi dotychczasową drogą, kapsułą).
  private var widgetRecording = false

  /// F2-APP: sowa nie zależy od widgetu (`widgetLive`); schowana tylko decyzją właściciela, wyłączona postać, brak
  /// ekranu albo nagranie z garbu.
  private var currentVisibility: GlaukaVisibility {
    enabled && placed && !widgetRecording ? model.visibility : .hidden
  }

  // MARK: chowanie do pasa i powrót (F2-APP, projekt §3)

  /// Hide (pigułka, menu, pasek stanu, upuszczenie na wcięcie): rozmowa się zamyka (nagranie anulowane), sowa leci
  /// do pasa i zostaje tam głową. Stan przeżywa restart.
  func hide() {
    guard !model.userHidden else { return }
    log("widget.pet hide")
    closeConversation()
    model.setHidden(true, now: nowMs())
    memory.hidden = true
    memory.store()
    fly(toBand: true)
    apply()
  }

  /// Klik w głowę w pasie albo „Show Glauka”: sowa wraca na ostatnie miejsce (0,35 s).
  func show() {
    guard model.userHidden else { return }
    log("widget.pet show")
    model.setHidden(false, now: nowMs())
    memory.hidden = false
    memory.store()
    fly(toBand: false)
    apply()
  }

  /// Schowana do pasa (pasek stanu: „Show Glauka” / „Hide Glauka”).
  var isHidden: Bool { model.userHidden }

  /// Punkt pasa, gdzie mieszka głowa: lewy koniec skorupy, inaczej środek górnej krawędzi ekranu głównego.
  private func bandHead() -> CGPoint {
    let w = WidgetR3Bridge.shared.leftWing.frame
    if w.width > 0 { return CGPoint(x: w.minX, y: w.midY) }
    if let s = shellFrame { return CGPoint(x: s.minX + 12, y: s.midY) }
    let m = GlaukaFloatPlacement.main(GlaukaPetController.screens())?.frame ?? .zero
    return CGPoint(x: m.midX, y: m.maxY - 12)
  }

  /// Lot panelu: do pasa (sowa maleje i gaśnie) albo z pasa na ostatnie miejsce.
  private func fly(toBand: Bool) {
    guard let p = panel, let o = origin else { return }
    let g = GlaukaFloatPanelGeometry.compute(origin: o, opening: GlaukaFloatOpening(pillLeft: store.mirrored, bubbleAbove: store.bubbleAbove))
    let h = bandHead()
    let at = GlaukaFloatPanelGeometry.compute(origin: CGPoint(x: h.x - GlaukaPetLayout.owl.width / 2, y: h.y - GlaukaPetLayout.owl.height / 2),
                                              opening: GlaukaFloatOpening(pillLeft: store.mirrored, bubbleAbove: store.bubbleAbove))
    flying = true
    if !toBand { p.setFrame(at.panel, display: false); p.stageFrontRegardless() }
    NSAnimationContext.runAnimationGroup({ ctx in
      ctx.duration = GlaukaFloatFlags.returnDuration
      ctx.timingFunction = CAMediaTimingFunction(name: toBand ? .easeIn : .easeOut)
      p.animator().setFrame(toBand ? at.panel : g.panel, display: true)
    }, completionHandler: { [weak self] in
      guard let self else { return }
      self.flying = false
      self.apply()
    })
  }

  // MARK: przeciąganie

  private func drag(_ on: Bool) {
    let mouse = NSEvent.mouseLocation
    guard let o = origin else { return }
    if on {
      if dragStart == nil {
        dragStart = (mouse, o)
        store.dragging = true
        log("widget.pet drag")
      }
      guard let st = dragStart else { return }
      let next = CGPoint(x: st.origin.x + mouse.x - st.mouse.x, y: st.origin.y + mouse.y - st.mouse.y)
      let over = band().map { GlaukaFloatPlacement.isDrop(next, band: $0) } ?? false
      if over != dropHover { dropHover = over; apply() }
      // W trakcie ruchu tylko dociśnięcie do ekranów (pod skorupę wypycha dopiero puszczenie, żeby dało się celować
      // w wcięcie).
      origin = GlaukaFloatPlacement.clamp(next, screens: GlaukaPetController.screens())
      placed = layout()
      return
    }
    guard dragStart != nil else { return }
    dragStart = nil
    store.dragging = false
    if dropHover {
      dropHover = false
      // Upuszczona na wcięcie: miejsce zostaje to sprzed przeciągania.
      log("widget.pet drop-notch")
      hide()
      return
    }
    let screens = GlaukaPetController.screens()
    let fixed = GlaukaFloatPlacement.clamp(origin ?? o, screens: screens, avoid: avoidZones())
    origin = fixed
    memory.save(fixed, layout: GlaukaFloatPlacement.layoutKey(screens))
    memory.store()
    apply()
  }

  /// Dom, cel upuszczenia i strefa omijania z jednej ramki od widgetu (skorupa z zasięgiem rozwinięcia).
  private var nearWidget: GlaukaWidgetZone { GlaukaWidgetZone(figure: shellFrame) }

  /// Cel upuszczenia: pas wcięcia z zasięgiem rozwinięcia (ta sama ramka co dom i strefa omijania); nil = widget nie stoi.
  private func band() -> CGRect? { nearWidget.drop(live: widgetLive) }

  /// Strefy, których sowa i dymek nie zasłaniają: ramka widgetu (ostatnia z W1).
  private func avoidZones() -> [CGRect] { nearWidget.avoid }

  /// Ekrany dla logiki położenia (identyfikator = UUID wyświetlacza, inaczej numer).
  static func screens() -> [GlaukaFloatScreen] {
    let main = NSScreen.screens.first
    return NSScreen.screens.map { s in
      let num = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
      var id = "d\(num)"
      if let u = CGDisplayCreateUUIDFromDisplayID(num)?.takeRetainedValue() {
        id = (CFUUIDCreateString(nil, u) as String?) ?? id
      }
      return GlaukaFloatScreen(id: id, frame: s.frame, visible: s.visibleFrame, isMain: s === main)
    }
  }

  private func scheduleDeadline(now: Double) {
    deadline?.invalidate()
    deadline = nil
    guard let at = model.nextDeadline(now: now) else { return }
    let t = Timer(timeInterval: max(0.05, (at - now) / 1000 + 0.02), repeats: false) { [weak self] _ in
      guard let self else { return }
      self.deadline = nil
      self.model.tick(now: self.nowMs())
      self.apply()
    }
    RunLoop.main.add(t, forMode: .common)
    deadline = t
  }

  private func ensurePanel() {
    guard panel == nil else { return }
    panel = GlaukaPetPanel(root: GlaukaPetRootHost(store: store, actions: actions))
    (panel?.contentView as? GlaukaPetHostingView)?.onScroll = { [weak self] e in self?.scrollOverOwl(e) ?? false }
    // Karta agenta bierze klawiaturę przy otwarciu (esc, ⌘R, ↵).
    AgentCardStore.shared.onFocus = { [weak self] in
      guard let p = self?.panel else { return }
      p.stageFrontRegardless()
      p.makeKey()
    }
    // Szkic do agenta na innym Macu bierze klawiaturę raz, przy otwarciu (tylko przy włączonym Multiplayerze).
    OwnDraftStore.shared.onFocus = { [weak self] in
      guard let p = self?.panel else { return }
      p.stageFrontRegardless()
      p.makeKey()
    }
    layout()
  }

  private func leftWingChanged(_ w: WidgetLeftWingInfo) {
    model.setFocus(w.focusActive, now: nowMs())
    apply()
  }

  /// F2-APP: panel wokół sowy w jej miejscu (pamięć per układ ekranów, dociśnięte do ekranu i spod skorupy W1);
  /// strona pigułki i dymku tam, gdzie jest miejsce. false = brak ekranu.
  @discardableResult
  func layout() -> Bool {
    let screens = GlaukaPetController.screens()
    guard !screens.isEmpty else { return false }
    let key = GlaukaFloatPlacement.layoutKey(screens)
    // Poza przeciąganiem: zapis, ostatnie miejsce albo dom przy widgecie, dociśnięte spod ramki widgetu.
    let o = dragStart != nil ? (origin ?? GlaukaFloatPlacement.defaultOrigin(screens))
      : nearWidget.place(saved: memory.position(layout: key) ?? origin, screens: screens)
    origin = o
    let open = GlaukaFloatPlacement.opening(o, screens: screens, avoid: avoidZones())
    let owlX = GlaukaFloatPanelGeometry.owlLeft + GlaukaPetLayout.owl.width / 2
    if store.owlX != owlX { store.owlX = owlX }
    // Kierunek nie zmienia się w trakcie przeciągania (treść nie skacze pod kursorem).
    if dragStart == nil || !store.dragging {
      if store.mirrored != open.pillLeft { store.mirrored = open.pillLeft }
      if store.bubbleAbove != open.bubbleAbove { store.bubbleAbove = open.bubbleAbove }
    }
    let gg = GlaukaFloatPanelGeometry.compute(origin: o, opening: GlaukaFloatOpening(pillLeft: store.mirrored, bubbleAbove: store.bubbleAbove))
    if store.owlTop != gg.owlTop { store.owlTop = gg.owlTop }
    // Powierzchnia rozmowy zawsze po lewej; przy ciasnym ekranie pod postacią (300…360 pt, nie poza ekranem).
    let scr = screens.first { $0.frame.contains(o) } ?? screens.first { $0.isMain } ?? screens[0]
    let room = o.x - scr.visible.minX
    let fit = GlaukaSurface.fit(room: room)
    if store.surfaceRoom != room { store.surfaceRoom = room }
    if store.surfaceWidth != fit.width { store.surfaceWidth = fit.width }
    if store.surfaceBelow != fit.below { store.surfaceBelow = fit.below }
    // Widoczny pas panelu (y w dół): część panelu pod paskiem menu albo poza krawędzią ekranu nie jest miejscem na treść.
    let vTop = min(max(0, gg.panel.maxY - scr.visible.maxY), gg.panel.height)
    let vBottom = max(vTop, min(gg.panel.height, gg.panel.maxY - scr.visible.minY))
    if store.visibleTop != vTop { store.visibleTop = vTop }
    if store.visibleBottom != vBottom { store.visibleBottom = vBottom }
    if let p = panel, p.frame != gg.panel { p.setFrame(gg.panel, display: false) }
    return panel != nil
  }

  private func installMonitors() {
    guard monitors.isEmpty else { return }
    let moved: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
    if let m = NSEvent.addGlobalMonitorForEvents(matching: moved, handler: { [weak self] _ in self?.pointer() }) {
      monitors.append(m)
    }
    if let m = NSEvent.addLocalMonitorForEvents(matching: moved, handler: { [weak self] e in self?.pointer(); return e }) {
      monitors.append(m)
    }
    if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
      self?.clickedOutside(inWidget: false)
    }) { monitors.append(m) }
    if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] e in
      // Klik w okno widgetu (skorupa, garb) nie zamyka rozmowy: garb sam kończy nagranie (§9 P0 klik-stop).
      if e.window !== self?.panel { self?.clickedOutside(inWidget: e.window is NotchPanel) }
      return e
    }) { monitors.append(m) }
  }

  private var contentOnScreen: CGRect {
    guard let p = panel, contentFrame != .zero else { return .zero }
    let f = p.frame
    return CGRect(x: f.minX + contentFrame.minX, y: f.maxY - contentFrame.maxY,
                  width: contentFrame.width, height: contentFrame.height).insetBy(dx: -4, dy: -4)
  }

  private func pointer() {
    let p = NSEvent.mouseLocation
    let onPet = store.visibility != .hidden && (contentOnScreen.contains(p) || dragStart != nil)
    if let panel, panel.ignoresMouseEvents == onPet { panel.ignoresMouseEvents = !onPet }
    if onPet { lastHoverAt = nowMs() }
    if store.hovering != onPet { store.hovering = onPet }
    if model.hovering != onPet {
      model.setHover(onPet, now: nowMs())
      apply()
    }
  }

  /// Klik poza sową i dymkiem zamyka rozmowę (jak Esc) — poza oknem widgetu (§9 P0).
  private func clickedOutside(inWidget: Bool) {
    guard store.conversation.isOpen else { return }
    if contentOnScreen.contains(NSEvent.mouseLocation) { return }
    if inWidget { log("widget.pet click-in-widget keep") }
    let fx = mutateConversation { $0.outsideClick(inWidget: inWidget) }
    guard !store.conversation.isOpen else { return }
    perform(fx)
    setConversation(false)
    apply()
  }

  // MARK: arkusz

  private func loadSheet() {
    sheetState = 1
    let port = port()
    LocalHTTP.shared.get(port: port, path: "/api/pets", timeoutMs: 3000) { [weak self] r in
      guard case let .response(200, body) = r, let path = GlaukaPetController.sheetPath(fromPets: body) else {
        DispatchQueue.main.async { self?.sheetState = 2; log("widget.pet sheet none") }
        return
      }
      LocalHTTP.shared.get(port: port, path: path, timeoutMs: 8000) { r2 in
        var sheet: GlaukaSheet?
        if case let .response(200, data) = r2, data.count <= 16 * 1024 * 1024 {
          sheet = GlaukaSheet.make(from: data, pixelWidth: Int(GlaukaPetLayout.owl.width * 2.5))
        }
        DispatchQueue.main.async {
          guard let self else { return }
          self.sheetState = 2
          self.store.hostSheet = sheet
          GlaukaAdvisorLook.setOwl(sheet)
          self.store.figureId = ""
          self.applyPerspectiveFigure(wave: false)
          log("widget.pet sheet \(sheet == nil ? "fail" : "ok rows=\(sheet!.rows)")")
        }
      }
    }
  }

  /// Ścieżka arkusza Glauki z `GET /api/pets` (tylko `/assets/pet/<id>/sheet`).
  static func sheetPath(fromPets data: Data) -> String? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let pets = o["pets"] as? [[String: Any]],
          let g = pets.first(where: { ($0["id"] as? String) == "glauka" }),
          let s = g["sheet"] as? String, s.hasPrefix("/assets/pet/"), !s.contains("..") else { return nil }
    return s
  }

  private func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }

  /// Nazwa domyślnego wejścia dźwięku (CoreAudio, bez otwierania mikrofonu i bez zgody); nil = nieznane.
  static func inputDeviceName() -> String? {
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
          id != 0 else { return nil }
    var name: Unmanaged<CFString>?
    var nsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    addr.mSelector = kAudioObjectPropertyName
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &nsize, &name) == noErr, let n = name else { return nil }
    return n.takeRetainedValue() as String
  }
}

// MARK: - stan auto wierszy (menu prawego kliku)

/// Kto jest w auto (z `superagent.agents` + nadpisania kliknięciem na 4 s, jak `pinOverrides` R2): ✓ przy „Auto”
/// w menu prawego kliku linii.
final class AutoToggleStore {
  private(set) var on: Set<String> = []
  private var overrides: [String: (on: Bool, until: Double)] = [:]
  private var server: Set<String> = []

  func isOn(_ id: String) -> Bool { on.contains(id) }

  func sync(_ v: SuperagentView?, now: Double) {
    server = Set((v?.agents ?? []).filter { $0.state != .done }.map(\.id))
    recompute(now: now)
  }

  func override(_ id: String, on o: Bool, now: Double) {
    overrides[id] = (o, now + 4000)
    recompute(now: now)
  }

  func clear(_ id: String) {
    overrides[id] = nil
    recompute(now: Date().timeIntervalSince1970 * 1000)
  }

  private func recompute(now: Double) {
    overrides = overrides.filter { $0.value.until > now && server.contains($0.key) != $0.value.on }
    var s = server
    for (id, o) in overrides { if o.on { s.insert(id) } else { s.remove(id) } }
    if s != on { on = s }
  }
}

// MARK: - F3-APP: pętla ⌥V (projekt §2 stany 1b–9, §10, §13)

/// Stan pętli ⌥V poza automatami (skrót, możliwości usługi, takt, zrzut w pamięci). Wątek główny.
final class GlaukaLoopState {
  let hotkeys = GlaukaHotkeyRegistrar(id: GlaukaHotkey.lookId)
  var plan = GlaukaHotkeyPlan()
  /// Galeria 1A: ⌥G pokaż/schowaj (drugi uchwyt, ten sam podpis).
  let toggleKeys = GlaukaHotkeyRegistrar(id: GlaukaHotkey.toggleId)
  var togglePlan = GlaukaHotkeyPlan()
  /// Runda 3 (K2): ⌃⌥G „Write” (trzeci uchwyt, ten sam podpis).
  let writeKeys = GlaukaHotkeyRegistrar(id: GlaukaHotkey.writeId)
  var writePlan = GlaukaHotkeyPlan()
  /// Esc na czas pytania o sekret na zrzucie (czwarty uchwyt), także gdy fokus jest w innym programie.
  let escKeys = GlaukaHotkeyRegistrar(id: GlaukaHotkey.escapeId)
  /// Śledzi fazę Look: skrót Esc stoi dokładnie tak długo jak pytanie o sekret (każda zmiana fazy, każdą drogą).
  var escWatch: AnyCancellable?
  var capability = GlaukaDraftCapability(draft: false, look: nil)
  var capabilityAt: Double = 0
  var capabilityLoading = false
  /// Kto trzyma mikrofon kapsuły w pętli: `look` (linia po ⌥V) albo `edit` (poprawka w karcie); nil = rozmowa.
  var micOwner: String?
  /// Ostatni widziany znacznik szkicu usługi (`glaukaDraft` w migawce) i trwające pobranie po jego zmianie.
  var remoteMark: GlaukaDraftMark?
  var remoteFetching = false
  /// Czekamy na końcowy tekst nagrania, żeby wysłać (⌥V / Enter / klik).
  var finishing = false
  var shotRect: CGRect?
  var ticker: Timer?
  var sentenceClear: DispatchWorkItem?
  var keyMonitor: Any?
  /// Klik w panel karty — budzi kartę z rozmowy.
  var wakeMonitor: Any?
  var settingsObserver: Any?
  var lastLookAt: Double = 0
  var lastShot: String?
  /// Z16a: narożniki wokół okna zrzutu (leniwie, dopiero przy pierwszym Look).
  lazy var corners = GlaukaCornersPanel()
  var lockObservers: [Any] = []
  lazy var client = GlaukaDraftClient(poster: LocalDaemonPoster(port: AppConfig.paths.port))
  /// Galeria 2A: doradcy (lista i opinia), obserwator zmian z Agent Gallery, monitor Tab w polu.
  lazy var gallery = GalleryClient(poster: LocalDaemonPoster(port: AppConfig.paths.port))
  var galleryOn = false
  var tabMonitor: Any?
}

extension GlaukaPetController {
  private var cardStore: GlaukaCardStore { WidgetR3Bridge.shared.glaukaCard }
  private var lookDir: String { AppConfig.paths.captures }

  func installLoop() {
    let bridge = WidgetR3Bridge.shared
    sweepLookShots()
    installLockObservers()
    bridge.glaukaCardActions = GlaukaCardActions(
      pick: { [weak self] id in self?.cardDo { $0.pick(id, now: $1) } },
      send: { [weak self] in self?.cardDo { $0.send(now: $1) } },
      copy: { [weak self] in self?.cardDo { $0.copy(now: $1) } },
      escape: { [weak self] in self?.loopEscape() },
      revise: { [weak self] t in
        self?.cardDo { $0.revise(t, now: $1) }
        self?.cardStore.edit = ""
      },
      undo: { [weak self] in self?.cardDo { $0.undo(now: $1) } },
      micEdit: { [weak self] in self?.editMic() },
      openTerminal: { [weak self] in self?.cardDo { c, _ in c.openTerminal() } },
      reopen: { [weak self] in
        guard let self else { return }
        self.cardStore.card.reopen(now: self.nowMs())
        self.loopSync()
      },
      discard: { [weak self] in self?.cardDo { $0.discard(now: $1) } },
      dropShot: { [weak self] in self?.lookDo { $0.dropShot() } },
      submitLook: { [weak self] in self?.lookSubmit() },
      secret: { [weak self] c in self?.lookDo { $0.answerSecret(c) } },
      openSettings: { [weak self] in
        GlaukaLook.openScreenSettings()
        self?.loopSentence(nil)
      },
      toggleLang: { [weak self] in
        guard let self else { return }
        self.cardStore.lang = self.cardStore.lang == "EN" ? "PL" : "EN"
      },
      setEdit: { [weak self] t in
        guard let self else { return }
        // Pierwszy znak z klawiatury kasuje nagranie poprawki (projekt §4).
        if self.loop.micOwner == "edit", !t.isEmpty { self.loopStopMic(cancel: true) }
        self.cardStore.edit = t
      },
      wake: { [weak self] in self?.cardDo { c, _ in c.wake(); return [] } })
    loop.hotkeys.onPressed = { [weak self] in self?.lookPressed(source: "hotkey") }
    loop.toggleKeys.onPressed = { [weak self] in
      log("glauka.toggle hotkey")
      GlaukaStatusToggle.shared.toggle()
    }
    loop.writeKeys.onPressed = { [weak self] in
      log("glauka.write hotkey")
      self?.writeFromHotkey()
    }
    GlaukaStatusToggle.shared.toggleKey = { [weak self] in
      guard let self, let hk = self.loop.togglePlan.registered else { return nil }
      return hk.display
    }
    loop.settingsObserver = WidgetSettingsStore.app.observe { [weak self] _ in
      DispatchQueue.main.async { self?.syncHotkey() }
    }
    // Karta z rozmowy nie bierze klawiatury sama, a po nowej wersji z rozmowy Enter nie wysyła; budzi ją i uzbraja
    // wyłącznie klik w nią (klawiatura dana panelowi programowo nie).
    loop.wakeMonitor = GlaukaLoopKeyRoute.installWake(isCard: { $0 is GlaukaCardPanel }) { [weak self] in
      guard let self, !self.cardStore.card.enterArmed else { return }
      log("glauka.draft card woken")
      self.cardDo { c, _ in c.wake(); return [] }
    }
    loop.keyMonitor = GlaukaLoopKeyRoute.install(
      source: { [weak self] w in w is GlaukaCardPanel ? .card : (w != nil && w === self?.panel ? .owl : .other) },
      state: { [weak self] in
        guard let self else { return (false, false) }
        // Otwarta karta agenta przykrywa pętlę: jej `esc` zamyka kartę, nie anuluje szkicu ani Look.
        if AgentCardStore.shared.isOpen { return (false, false) }
        return (GlaukaLoopRows.active(self.cardStore), self.cardStore.look.active)
      },
      handle: { [weak self] e in self?.loopKey(e) ?? false })
    // Pytanie o sekret obiecuje `esc cancel` także wtedy, gdy klawiatura jest w innym programie.
    loop.escWatch = cardStore.$look.map { GlaukaLoopKeyPolicy.escapeEverywhere($0.phase) }.removeDuplicates()
      .sink { [weak self] on in
        guard let self else { return }
        if on { self.loop.escKeys.register(.escape) } else { self.loop.escKeys.unregister() }
      }
    loop.escKeys.onPressed = { [weak self] in
      guard let self, case .askingSecret = self.cardStore.look.phase else { return }
      log("glauka.look esc everywhere")
      self.lookDo { $0.cancel() }
    }
    refreshCapability()
  }

  // MARK: możliwości usługi i skrót

  /// `GET /api/capabilities` → `commander.glauka.draft`/`look`. Bez `draft` skrót nie jest rejestrowany (§13).
  func refreshCapability() {
    guard !loop.capabilityLoading else { return }
    loop.capabilityLoading = true
    loop.capabilityAt = nowMs()
    LocalHTTP.shared.get(port: port(), path: "/api/capabilities", timeoutMs: 2000) { [weak self] r in
      DispatchQueue.main.async {
        guard let self else { return }
        self.loop.capabilityLoading = false
        if case let .response(200, body) = r {
          let c = GlaukaDraftCapability.fromCapabilities(body)
          if c != self.loop.capability { log("glauka.loop capability draft=\(c.draft ? 1 : 0) look=\(c.look ?? "-")") }
          self.loop.capability = c
          self.galleryCapability(GalleryCapability.gallery(fromCapabilities: body))
          // nil (komendant jeszcze nie wstał albo zatrzymany) nie zmienia stanu: zostaje poprzedni fakt.
          if let needs = NeedsClaude.fromCapabilities(body) {
            if needs != self.store.needsClaude { log("glauka.needs-claude \(needs ? 1 : 0)") ; self.store.needsClaude = needs }
            GlaukaPerspectiveMenu.shared.needsClaude = needs
          }
        }
        self.syncHotkey()
      }
    }
  }

  func syncHotkey() {
    syncToggleHotkey()
    syncWriteHotkey()
    let setting = WidgetSettingsStore.app.value.lookHotkey
    // Szlif Z4a/b: Look w pigułce i menu tylko przy usłudze ze szkicem; skrót z ustawień (nil = Off).
    if store.lookAvailable != loop.capability.draft { store.lookAvailable = loop.capability.draft }
    if store.lookKey != setting?.display { store.lookKey = setting?.display }
    switch loop.plan.update(setting: setting, draftAvailable: loop.capability.draft && enabledForLoop) {
    case .none: break
    case .unregister:
      loop.hotkeys.unregister()
      log("glauka.hotkey off")
    case let .register(hk):
      let st = loop.hotkeys.register(hk)
      if case let .failed(code) = st { log("glauka.hotkey failed \(code)") } else { log("glauka.hotkey on") }
      if let sentence = loop.plan.registered(hk, status: st) { loopSentence(sentence) }
    }
  }

  private var enabledForLoop: Bool { WidgetSettingsStore.app.value.glaukaCharacter }

  /// Galeria 1A (projekt §3): ⌥G nie zależy od usługi; postać wyłączona = skrót niezarejestrowany.
  func syncToggleHotkey() {
    let s = WidgetSettingsStore.app.value
    let want = s.toggleHotkey == s.lookHotkey ? nil : s.toggleHotkey
    switch loop.togglePlan.update(setting: want, draftAvailable: enabledForLoop) {
    case .none: break
    case .unregister:
      loop.toggleKeys.unregister()
      log("glauka.toggle-hotkey off")
    case let .register(hk):
      let st = loop.toggleKeys.register(hk)
      if case let .failed(code) = st {
        log("glauka.toggle-hotkey failed \(code)")
        _ = loop.togglePlan.registered(hk, status: st)
        loopSentence(hk.takenSentence())
      } else {
        log("glauka.toggle-hotkey on")
        if let sentence = loop.togglePlan.registered(hk, status: st) { loopSentence(sentence) }
      }
    }
  }

  /// Runda 3 (K2): ⌃⌥G otwiera pole pisania przy postaci (działa bez usługi szkicu; postać wyłączona = brak skrótu).
  func syncWriteHotkey() {
    let s = WidgetSettingsStore.app.value
    let want = (s.writeHotkey == s.lookHotkey || s.writeHotkey == s.toggleHotkey) ? nil : s.writeHotkey
    let shown = want?.display
    if store.writeKey != shown { store.writeKey = shown }
    switch loop.writePlan.update(setting: want, draftAvailable: enabledForLoop) {
    case .none: break
    case .unregister:
      loop.writeKeys.unregister()
      if store.writeKey != nil { store.writeKey = nil }
      log("glauka.write-hotkey off")
    case let .register(hk):
      let st = loop.writeKeys.register(hk)
      if case let .failed(code) = st {
        log("glauka.write-hotkey failed \(code)")
        _ = loop.writePlan.registered(hk, status: st)
        store.writeKey = nil
        loopSentence(hk.takenSentence())
      } else {
        log("glauka.write-hotkey on")
        if let sentence = loop.writePlan.registered(hk, status: st) { loopSentence(sentence) }
      }
    }
  }

  // MARK: ⌥V i linia „patrzy i słucha”

  func lookPressed(source: String) {
    let now = nowMs()
    log("glauka.look press \(source)")
    if blockedByMissingClaude() { return }
    guard loop.capability.draft else { refreshCapability(); return }
    if cardStore.look.active {
      // Drugie ⌥V = wyślij wcześniej (w trakcie zrzutu nic).
      lookSubmit()
      return
    }
    if now - loop.lastLookAt < 400 { return }       // podwójne wciśnięcie
    loop.lastLookAt = now
    // F4: pierwszy Look pokazuje arkusz zgód raz (prośba systemowa dopiero po „Allow”); potem pętla rusza sama.
    if !GlaukaDeskPrefs.shared.consentShown {
      GlaukaPermissionsSheet.ifNeeded(.look) {}
    }
    // ⌥V w trakcie rozmowy: rozmowa się zamyka, pętla „patrz” przejmuje mikrofon.
    if store.conversation.isOpen { closeConversation() }
    // Odłożenie bez odrzucenia: szkic zostaje w usłudze i po Look wraca na początek kolejki.
    if cardStore.card.isOpen { cardDo { $0.escape(now: $1, park: true) } }
    cardStore.thumb = nil
    cardStore.heard = ""
    cardStore.lang = (BoardWebConfig.language == "pl") ? "PL" : "EN"
    // F4: „Never send images” = Look jak przy usłudze tekstowej (sam tekst odczytany lokalnie, bez obrazu).
    let serviceLook = GlaukaDeskPrefs.noImage(serviceLook: loop.capability.look,
                                              neverSendImages: GlaukaDeskPrefs.shared.neverSendImages)
      ? "text" : loop.capability.look
    lookDo { $0.trigger(now: now, serviceLook: serviceLook) }
    GlaukaLook.capture(directory: lookDir) { [weak self] r in
      guard let self else { return }
      let t = self.nowMs()
      switch r {
      case let .success(shot):
        self.cardStore.thumb = shot.thumb
        self.loop.shotRect = shot.rect
        GlaukaShotLedgerStore.add(shot.name, at: t)
        self.lookDo { $0.shotReady(name: shot.name, text: shot.text, frontApp: shot.frontApp, now: t) }
      case let .failure(f):
        self.cardStore.settingsButton = f == .noPermission
        self.lookDo { $0.shotFailed(f.sentence) }
        self.cardStore.settingsButton = f == .noPermission
      }
    }
  }

  func lookSubmit() {
    guard cardStore.look.phase == .listening else { return }
    if loop.micOwner == "look", cardStore.look.livePartials,
       !cardStore.heard.trimmingCharacters(in: .whitespaces).isEmpty {
      // Silnik z wynikami częściowymi: czekamy na końcowy tekst nagrania, potem wysyłka (jak dotąd).
      loop.finishing = true
      _ = WidgetVoice.shared.micClickedForCapsule(lang: cardStore.lang.lowercased())
      return
    }
    // Galeria 1A: po samym głosie (whisper) `requestSend` kończy nagranie i czeka na przepisanie, zamiast je kasować.
    let now = nowMs()
    lookDo { $0.requestSend(now: now) }
  }

  func loopHeard(_ partial: String, levels: [Double]) {
    if loop.micOwner == "look" {
      cardStore.levels = levels
      if cardStore.heard != partial { cardStore.heard = partial }
      let now = nowMs()
      if let kind = VoiceBridge.shared.activeEngineKind, cardStore.look.livePartials != kind.partialResults {
        cardStore.look.setEngine(livePartials: kind.partialResults)
        log("glauka.look engine partials=\(kind.partialResults ? 1 : 0)")
      }
      // Galeria 1A: głos z poziomu dźwięku (ten sam próg co `AutoEndpoint`), nie tylko ze słów.
      if let l = levels.last, l >= AutoEndpoint.speechLevel {
        if cardStore.look.lastVoiceAt == nil { log("glauka.look voice") }
        cardStore.look.voice(now: now)
      }
      cardStore.look.heard(partial, now: now)
    } else if loop.micOwner == "edit" {
      cardStore.editListening = true
      if !partial.isEmpty { cardStore.edit = partial }
    }
  }

  /// Końcowy tekst nagrania pętli (nil = nagranie padło).
  func loopMicText(_ text: String?) {
    let owner = loop.micOwner
    loop.micOwner = nil
    cardStore.editListening = false
    if owner == "edit" {
      if let t = text, !t.isEmpty { cardDo { $0.revise(t, now: $1) }; cardStore.edit = "" }
      return
    }
    let now = nowMs()
    if let t = text { cardStore.heard = t; cardStore.look.heard(t, now: now) }
    if loop.finishing || text != nil || cardStore.look.phase == .transcribing {
      loop.finishing = false
      log("glauka.look text \(text == nil ? "none" : "words=\(text!.split(whereSeparator: { $0.isWhitespace }).count)")")
      lookDo { $0.finalText(text, now: now) }
    }
  }

  func editMic() {
    if loop.micOwner == "edit" {
      _ = WidgetVoice.shared.micClickedForCapsule(lang: cardStore.lang.lowercased())   // drugi klik = koniec
      return
    }
    guard loop.micOwner == nil, cardStore.card.phase == .ready else { return }
    if WidgetVoice.shared.micClickedForCapsule(lang: cardStore.lang.lowercased()) {
      loop.micOwner = "edit"
      cardStore.editListening = true
    }
  }

  func loopStopMic(cancel: Bool) {
    guard loop.micOwner != nil else { return }
    loop.micOwner = nil
    loop.finishing = false
    cardStore.editListening = false
    if cancel { WidgetVoice.shared.cancelCapsuleRecording() }
  }

  // MARK: efekty

  private func lookDo(_ f: (inout GlaukaLookSession) -> [GlaukaLookEffect]) {
    var s = cardStore.look
    let fx = f(&s)
    cardStore.look = s
    for e in fx {
      switch e {
      case .startListening:
        if WidgetVoice.shared.micClickedForCapsule(lang: cardStore.lang.lowercased()) { loop.micOwner = "look" }
      case .stopListening:
        if loop.micOwner == "look", !loop.finishing {
          // Strażnik klasy błędu (projekt §1.1 iii): kasowanie nagrania, w którym był głos, gubi słowa.
          if s.spoke, s.phase == .sent { log("look.words-dropped") }
          loopStopMic(cancel: true)
        }
      case .finishListening:
        if loop.micOwner == "look" {
          loop.finishing = true
          log("voice.finish look")
          _ = WidgetVoice.shared.micClickedForCapsule(lang: cardStore.lang.lowercased())   // drugi klik = stop i tekst
        } else {
          // Mikrofon już oddał nagranie: przepisanie się nie zacznie, wysyłka po limicie czasu w takcie.
          log("voice.finish look no-mic")
        }
      case .deleteShot:
        let name = cardStore.look.shot ?? s.shot ?? lastShot
        GlaukaLook.discard(name, directory: lookDir)
        GlaukaShotLedgerStore.remove(name)
        lastShot = nil
        cardStore.thumb = nil
      case let .say(text):
        loopSentence(text)
      case let .submit(message, look):
        lastShot = look.shot
        // Szlif 11: Look z wybranym doradcą daje opinię (z obrazem), nie szkic.
        switch GlaukaLookRoute.pick(perspectiveId: store.perspective?.id) {
        case .draft: loopRequestDraft(message: message, look: look)
        case .opinion:
          log("glauka.look route=opinion")
          cardStore.look.finish()
          askAdvisor(message: message, spoken: s.spoke, look: look)
        }
      }
    }
    if let n = cardStore.look.shot { lastShot = n }
    loopSync()
  }

  /// Nazwa pliku zrzutu do skasowania po odpowiedzi modelu albo porzuceniu szkicu.
  private var lastShot: String? {
    get { loop.lastShot }
    set { loop.lastShot = newValue }
  }

  private func loopRequestDraft(message: String, look: GlaukaLookPayload?, conversationId: String? = nil) {
    let request = cardStore.card.begin(now: nowMs())
    let words = message.split(whereSeparator: { $0.isWhitespace }).count
    log("glauka.draft ask origin=\(look == nil ? "talk" : "look") image=\(look?.noImage == false ? 1 : 0) words=\(words)")
    loop.client.draft(message: message, conversationId: conversationId, look: look) { [weak self] r in
      DispatchQueue.main.async { self?.draftReply(r, request: request) }
    }
    loopSync()
  }

  /// Odpowiedź na prośbę `request`. Spóźniona (karta zamknięta Esc w „Looking…” albo jest już nowsza prośba) nie
  /// otwiera karty, nie kończy cudzego Look i nie pokazuje zdania błędu. Gdy nowsza prośba odbiła się jako zajęta,
  /// szkic spóźnionej staje jako odłożony (`GlaukaDraftCard.received(_:now:request:)`).
  private func draftReply(_ r: Result<GlaukaDraft, GlaukaDraftFailure>, request: Int) {
    if cardStore.card.stale(request) {
      log("glauka.draft late reply")
      if case let .success(d) = r { cardDo { $0.received(d, now: $1, request: request) } }
      return
    }
    cardStore.look.finish()
    switch r {
    case let .success(d):
      log("glauka.draft ready rev=\(d.rev) rows=\(d.rows.count) to=\(d.to == nil ? 0 : 1)")
      cardDo { $0.received(d, now: $1, request: request) }
    case let .failure(f):
      log("glauka.draft fail \(f)")
      cardDo { $0.failed(f, now: $1, request: request) }
      if !cardStore.card.isOpen { loopSentence(f.sentence) }
    }
  }

  private func cardDo(_ f: (inout GlaukaDraftCard, Double) -> [GlaukaCardEffect]) {
    var c = cardStore.card
    let fx = f(&c, nowMs())
    cardStore.card = c
    for e in fx { cardEffect(e) }
    loopSync()
  }

  private func cardEffect(_ e: GlaukaCardEffect) {
    let client = loop.client
    let back: @Sendable (Result<GlaukaDraft, GlaukaDraftFailure>) -> Void = { [weak self] r in
      DispatchQueue.main.async {
        guard let self else { return }
        switch r {
        case let .success(d): self.cardDo { $0.received(d, now: $1) }
        case let .failure(f): self.cardFailed(f)
        }
      }
    }
    switch e {
    case let .target(id, agentId):
      log("glauka.draft target")
      client.target(draftId: id, agentId: agentId, completion: back)
    case let .revise(id, message):
      log("glauka.draft revise")
      client.draft(message: message, draftId: id, completion: back)
    case let .undo(id):
      log("glauka.draft undo")
      client.undo(draftId: id, completion: back)
    case let .send(id, rev, sig):
      log("glauka.draft send")
      client.send(draftId: id, rev: rev, sig: sig) { [weak self] r in
        DispatchQueue.main.async {
          guard let self else { return }
          switch r {
          case let .success(o):
            log("glauka.draft send \(o.sent ? "sent" : "refused \(o.reason ?? "-")")")
            self.cardDo { $0.sendResult(sent: o.sent, text: o.text, next: o.next, now: $1) }
          case let .failure(f):
            log("glauka.draft send fail \(f)")
            self.cardFailed(f)
          }
        }
      }
    case let .close(id, why):
      log("glauka.draft close \(why)")
      client.close(draftId: id, why: why) { [weak self] r in
        DispatchQueue.main.async { self?.nextFromQueue(r, after: id) }
      }
    case let .copy(text):
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      log("glauka.draft copy")
    case let .openTerminal(agentId):
      WidgetController.shared.focusAgent(agentId, ackKey: nil) { _ in }
    case .dropShot:
      GlaukaLook.discard(lastShot, directory: lookDir)
      GlaukaShotLedgerStore.remove(lastShot)
      lastShot = nil
    }
  }

  /// Błąd trasy szkicu. Szkic, którego usługa już nie ma (wygasł), mógł ustąpić miejsca następnemu z kolejki: karta
  /// pyta o widoczny szkic i pokazuje go jako nową kartę.
  private func cardFailed(_ f: GlaukaDraftFailure) {
    cardDo { $0.failed(f, now: $1) }
    guard f == .gone else { return }
    loop.client.get { [weak self] r in DispatchQueue.main.async { self?.nextFromQueue(r, after: nil) } }
  }

  /// Usługa pokazała następny szkic z kolejki w miejsce zamkniętego: nowa karta (cicha, Enter rozbrojony). W trakcie
  /// Look karta należy do pętli; szkic z Look i tak weźmie miejsce widocznego, a ten wróci na początek kolejki.
  private func nextFromQueue(_ r: Result<GlaukaDraft?, GlaukaDraftFailure>, after closedId: String?) {
    guard case let .success(next?) = r, !cardStore.look.active else { return }
    var shown = false
    cardDo { card, now in
      shown = card.arrive(next, after: closedId, now: now)
      return []
    }
    if shown { freshCard(next) }
  }

  /// Widoczny szkic usługi zmienił się poza kartą (Send albo Discard z telefonu, szkic z rozmowy na telefonie): ta sama
  /// kolejka, ten sam stan. Jedno pobranie naraz i jedno na znacznik; w trakcie Look karta należy do pętli.
  private func remoteDraft(_ mark: GlaukaDraftMark) {
    guard !cardStore.look.active, mark != loop.remoteMark, !loop.remoteFetching else { return }
    var step = GlaukaDraftCard.RemoteStep.none
    cardDo { card, now in step = card.remote(mark, now: now); return [] }
    loop.remoteMark = mark
    guard step == .fetch else { return }
    loop.remoteFetching = true
    loop.client.get { [weak self] r in
      DispatchQueue.main.async {
        guard let self else { return }
        self.loop.remoteFetching = false
        // Pobranie nie wyszło: następna migawka z tym samym znacznikiem spróbuje jeszcze raz.
        guard case let .success(d?) = r else { if case .failure = r { self.loop.remoteMark = nil }; return }
        if self.cardStore.card.notchDraftId == d.id { self.cardDo { $0.received(d, now: $1) } }
        else { self.nextFromQueue(.success(d), after: nil) }
      }
    }
  }

  /// Nowa karta z kolejki nie dziedziczy notatki poprawki ani nagrywania poprzedniej.
  private func freshCard(_ d: GlaukaDraft) {
    log("glauka.draft next from queue waiting=\(d.waiting)")
    if loop.micOwner == "edit" { loopStopMic(cancel: true) }
    cardStore.edit = ""
  }

  // MARK: migawka, klawisze, takt

  func loopSnapshot(_ data: Data) {
    // Bez szkicu albo bez Claude Code co minutę od nowa: po instalacji Claude Code sowa wraca do pracy sama.
    if !loop.capability.draft || store.needsClaude, nowMs() - loop.capabilityAt > 60_000 { refreshCapability() }
    if loop.capability.draft, let mark = GlaukaDraftMark.decode(data) { remoteDraft(mark) }
    guard cardStore.card.draft != nil, let s = GlaukaReachSnapshot.decode(data) else { return }
    cardStore.card.snapshot(s)
  }

  /// Enter, ↑↓, ⌘C, ⌘Z, Esc w karcie i w linii. true = obsłużone.
  func loopKey(_ e: NSEvent) -> Bool {
    if cardStore.look.active {
      switch e.keyCode {
      case 53: lookDo { $0.cancel() }; return true
      case 36, 76:
        // Z17d: przy pytaniu o sekret Enter wybiera domyślne „Send text only”.
        if case .askingSecret = cardStore.look.phase { lookDo { $0.enter(isRepeat: e.isARepeat, now: nowMs()) } }
        else { lookSubmit() }
        return true
      default: return false
      }
    }
    return GlaukaLoopKeyRoute.cardRoute(e, edit: cardStore.edit, escape: { loopEscape() },
                                        apply: { k in cardDo { $0.key(k, now: $1) } })
  }

  func loopEscape() {
    if cardStore.look.active { lookDo { $0.cancel() }; return }
    loopStopMic(cancel: true)
    cardDo { $0.escape(now: $1) }
  }

  /// Zdanie pod wcięciem na 4 s (nil = zdejmij).
  func loopSentence(_ text: String?) {
    loop.sentenceClear?.cancel()
    cardStore.sentence = text
    if text == nil { cardStore.settingsButton = false }
    if text != nil {
      let w = DispatchWorkItem { [weak self] in self?.loopSentence(nil) }
      loop.sentenceClear = w
      DispatchQueue.main.asyncAfter(deadline: .now() + (cardStore.settingsButton ? 8 : 4), execute: w)
    }
    loopSync()
  }

  /// Prośba „tell Docs to…” z rozmowy przy sowie → szkic w tej samej karcie. true = przejęte.
  func loopDraftFromTalk(_ message: String) -> Bool {
    guard loop.capability.draft, GlaukaDraftIntent.matches(message) else { return false }
    let cid = store.conversation.conversationId
    closeConversation()
    loopRequestDraft(message: message, look: nil, conversationId: cid)
    return true
  }

  /// Widoczność, klawiatura, bursztynowa kropka i takt (250 ms; 40 ms przy biegnącym punkcie).
  func loopSync() {
    let bridge = WidgetR3Bridge.shared
    cardStore.now = nowMs()
    // W8, W9: Look i „Thinking…” stoją na lewej powierzchni przy postaci; panel pod wcięciem ich nie rysuje.
    let leftScene = GlaukaLoopRows.active(cardStore)
    let visible = cardStore.visible && !leftScene
    if bridge.glaukaCardVisible != visible { bridge.glaukaCardVisible = visible }
    if leftScene, let p = panel, !p.isKeyWindow {
      p.stageFrontRegardless()
      p.makeKey()
    }

    // Z2: klawiatura przez całą pętlę (patrzy i słucha, Looking…, karta); po „Sent”, Esc i zamknięciu — oddana.
    var cardOpen = cardStore.card.isOpen
    if case .sent = cardStore.card.phase { cardOpen = false }
    let wantsKey = !leftScene && GlaukaLoopKeyPolicy.wantsKey(lookActive: cardStore.look.active, cardOpen: cardOpen,
                                                               quiet: cardStore.card.quiet)
    if bridge.glaukaCardKey != wantsKey {
      bridge.glaukaCardKey = wantsKey
      log(wantsKey ? "glauka.loop key on" : "glauka.loop key off")
    }
    let parked = cardStore.card.phase == .parked
    if model.userHidden, bridge.glaukaPending != parked { bridge.glaukaPending = parked }
    // Z16a: narożniki wokół zrzutu tylko w „patrzy i słucha”; znikają po wysyłce, Esc i ×.
    let look = cardStore.look
    loop.corners.show(around: GlaukaCorners.visible(phase: look.phase, shotDropped: look.shotDropped, shotRect: loop.shotRect)
      ? loop.shotRect : nil)
    if !contentOnScreen.isEmpty { bridge.glaukaAnchor = CGPoint(x: contentOnScreen.midX, y: contentOnScreen.minY) }
    let needs = cardStore.look.active || cardStore.card.phase == .parked || cardStore.card.isOpen
    // Runda 3 (ruch): punkt wysyłki i przesuw kresek liczy `TimelineView(.animation)` w karcie — zegar stanu zostaje
    // jeden, 0,25 s (bez osobnego zegara 40 ms przy wysyłce).
    if needs {
      if loop.ticker == nil {
        loop.ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
          self?.loopTick()
        }
      }
    } else {
      loop.ticker?.invalidate()
      loop.ticker = nil
    }
  }

  private func loopTick() {
    let now = nowMs()
    cardStore.now = now
    if (cardStore.look.phase == .listening && !loop.finishing) || cardStore.look.phase == .transcribing {
      lookDo { $0.tick(now: now) }
    }
    let before = cardStore.card.phase
    let waited = cardStore.card.phase == .parked ? cardStore.card.draft.map { ($0.id, $0.waiting) } : nil
    var c = cardStore.card
    let fx = c.tick(now: now)
    if c != cardStore.card { cardStore.card = c }
    for e in fx { cardEffect(e) }
    if before != cardStore.card.phase || !fx.isEmpty { loopSync() }
    if case .sent = before, cardStore.card.phase == .ready, let d = cardStore.card.draft { freshCard(d) }
    // Odłożony szkic wygasł, a za nim coś czekało: usługa pokaże następny po swoim terminie (chwilę później niż karta).
    if let (id, n) = waited, n > 0, cardStore.card.phase == .closed {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
        self?.loop.client.get { r in
          DispatchQueue.main.async { self?.nextFromQueue(r, after: id) }
        }
      }
    }
  }
}

// MARK: - Z10b/c: blokada ekranu i sprzątanie zrzutów Look

extension GlaukaPetController {
  /// Blokada ekranu (`com.apple.screenIsLocked`) i przełączenie użytkownika (`sessionDidResignActive`).
  func installLockObservers() {
    guard loop.lockObservers.isEmpty else { return }
    let ws = NSWorkspace.shared.notificationCenter
    loop.lockObservers.append(ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil,
                                             queue: .main) { [weak self] _ in self?.screenLocked("session") })
    loop.lockObservers.append(DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
        self?.screenLocked("lock")
      })
  }

  /// Pętla Look gaśnie bez wysyłki, zrzut znika, mikrofon stop, rozmowa zamknięta; otwarta karta → odłożona.
  func screenLocked(_ why: String) {
    let card = WidgetR3Bridge.shared.glaukaCard
    let steps = GlaukaLockReaction.steps(lookActive: card.look.active, micOn: loop.micOwner != nil,
                                         hasShot: card.look.shot != nil || loop.lastShot != nil,
                                         conversationOpen: store.conversation.isOpen, cardOpen: card.card.isOpen)
    for st in steps {
      switch st {
      case .cancelLook:
        var s = card.look
        let fx = s.lock()
        card.look = s
        if fx.contains(.deleteShot) { discardLockShot(s.shot) }
      case .stopMic: loopStopMic(cancel: true)
      case .deleteShot: discardLockShot(nil)
      case .closeConversation: closeConversation()
      case .parkCard: loopEscape()
      }
    }
    card.thumb = nil
    loop.shotRect = nil
    loopSync()
    log("glauka.loop \(why) steps=\(steps.count)")
  }


  private func discardLockShot(_ name: String?) {
    let dir = AppConfig.paths.captures
    for n in Set([name, WidgetR3Bridge.shared.glaukaCard.look.shot, loop.lastShot].compactMap { $0 }) {
      GlaukaLook.discard(n, directory: dir)
      GlaukaShotLedgerStore.remove(n)
    }
    loop.lastShot = nil
  }

  /// Start: zrzuty Look starsze niż 15 min (wyłącznie te ze spisu aplikacji, nie zwykłe zrzuty) do kosza.
  func sweepLookShots() {
    let dir = AppConfig.paths.captures
    let stale = GlaukaShotLedgerStore.sweep(now: nowMs()) { name in
      guard let p = CaptureLogic.path(directory: dir, name: name) else { return false }
      return FileManager.default.fileExists(atPath: p)
    }
    for n in stale { GlaukaLook.discard(n, directory: dir) }
    if !stale.isEmpty { log("glauka.look sweep \(stale.count)") }
  }
}

/// Spis zrzutów Look w UserDefaults (nazwy plików, bez treści); czysta logika w `GlaukaShotLedger`.
enum GlaukaShotLedgerStore {
  static let key = "glauka.lookShots"
  private static var defaults: UserDefaults { .standard }

  static func load() -> GlaukaShotLedger {
    GlaukaShotLedger(shots: (defaults.dictionary(forKey: key) as? [String: Double]) ?? [:])
  }
  static func save(_ l: GlaukaShotLedger) {
    if l.shots.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(l.shots, forKey: key) }
  }
  static func add(_ name: String, at now: Double) { var l = load(); l.add(name, at: now); save(l) }
  static func remove(_ name: String?) {
    guard let name else { return }
    var l = load()
    guard l.shots[name] != nil else { return }
    l.remove(name); save(l)
  }
  static func sweep(now: Double, exists: (String) -> Bool) -> [String] {
    var l = load()
    let stale = l.sweep(now: now, exists: exists)
    save(l)
    return stale
  }
}

// MARK: - Galeria 2A: bęben perspektyw i opinia doradcy (projekt §5)

extension GlaukaPetController {
  private var nowS: Double { Date().timeIntervalSince1970 }

  /// Usługa umie doradców: lista komór z `/api/glauka/advisors`, obserwator zmian z okna, Tab w polu.
  fileprivate func galleryCapability(_ on: Bool) {
    guard on != loop.galleryOn else { if on { refreshAdvisors() }; return }
    loop.galleryOn = on
    log("glauka.gallery capability \(on ? 1 : 0)")
    if on {
      refreshAdvisors()
      GlaukaDeskController.advisorsChanged = { [weak self] in self?.refreshAdvisors() }
      GlaukaStatusToggle.shared.choose = { [weak self] name in
        guard let id = GlaukaPerspectiveMenu.shared.id(forName: name) else { return }
        self?.choosePerspective(id, source: "menu")
      }
      if loop.tabMonitor == nil {
        loop.tabMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
          guard let self, e.window === self.panel, self.store.conversation.isOpen, self.store.cylinder.count > 1 else { return e }
          // ⌥↑ / ⌥↓ w polu — poprzednia / następna perspektywa, bez menu (⌃ ze strzałkami to Mission Control).
          let f = e.modifierFlags
          if let d = GlaukaPerspectivePicker.stepKey(keyCode: e.keyCode, option: f.contains(.option),
                                                     control: f.contains(.control), command: f.contains(.command)) {
            self.stepPerspective(d)
            return nil
          }
          guard e.keyCode == 48, WidgetSettingsStore.app.value.drumTab else { return e }
          self.stepPerspective(e.modifierFlags.contains(.shift) ? -1 : 1)
          return nil
        }
      }
    } else {
      store.cylinder = GlaukaCylinder()
      store.advisors = [Advisor.hostId: .host]
    }
  }

  func refreshAdvisors() {
    guard loop.galleryOn else { return }
    loop.gallery.list { [weak self] r in
      DispatchQueue.main.async {
        guard let self, case let .success(l) = r else { return }
        var map: [String: Advisor] = [Advisor.hostId: l.advisors.first(where: \.isHost) ?? .host]
        let on = l.advisors.filter { $0.enabled && !$0.isHost && $0.state == .ready }
          .sorted { ($0.order ?? 99) < ($1.order ?? 99) }
        for a in on { map[a.id] = a }
        self.store.advisors = map
        var c = self.store.cylinder
        c.setIds([Advisor.hostId] + on.map(\.id))
        if l.active != c.selectedId, map[l.active] != nil { c.choose(l.active, now: self.nowS) }
        c.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        self.store.cylinder = c
        GlaukaPerspectiveMenu.shared.update(advisors: [map[Advisor.hostId]!] + on, active: c.selectedId)
        self.applyPerspectiveFigure(wave: false)
      }
    }
  }

  /// Przewinięcie nad sową (albo nad bębnem): obrót z zatrzaskiem. `true` = zdarzenie przejęte.
  fileprivate func scrollOverOwl(_ e: NSEvent) -> Bool {
    guard loop.galleryOn, store.cylinder.count > 1, let p = panel else { return false }
    let at = e.locationInWindow
    let y = p.frame.height - at.y
    let L = GlaukaPetLayout.self
    let owl = CGRect(x: store.owlX - L.owl.width / 2, y: store.owlTop, width: L.owl.width, height: L.owl.height)
    // Otwarty bęben: obrót działa nad postacią i nad całym bębnem (stoi na postaci albo pod nią).
    let area = store.cylinder.visible
      ? owl.union(GlaukaCylinderLayout.frame(owlLeft: owl.minX, owlTop: store.owlTop).rect) : owl.insetBy(dx: -4, dy: -4)
    guard area.contains(CGPoint(x: at.x, y: y)) else { return false }
    let dy = Double(e.hasPreciseScrollingDeltas ? -e.scrollingDeltaY : -e.scrollingDeltaY * 10)
    let momentum = e.momentumPhase != []
    var c = store.cylinder
    c.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let clicks = c.scroll(dy: dy, momentum: momentum, now: nowS)
    if e.phase == .ended || e.phase == .cancelled || e.momentumPhase == .ended || (!e.hasPreciseScrollingDeltas) {
      c.release(now: nowS)
    }
    store.cylinder = c
    if clicks > 0 { detent(clicks) }
    return true
  }

  private func detent(_ clicks: Int) {
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    if WidgetSettingsStore.app.value.soundsOn { TestRun.play(NSSound(named: "Tink")) }
    persistPerspective()
  }

  func stepPerspective(_ dir: Int) {
    guard store.cylinder.count > 1 else { return }
    var c = store.cylinder
    c.step(dir, now: nowS)
    store.cylinder = c
    detent(1)
    applyPerspectiveFigure(wave: false)
    // Runda 3 (K3): nazwa przy postaci na 1,2 s, tylko przy zamkniętej rozmowie.
    if !store.conversation.isOpen {
      let short = store.picker.shortName
      let name = store.needsClaude && store.perspective != nil ? NeedsClaude.advisorName(short) : short
      store.switchName = name
      DispatchQueue.main.asyncAfter(deadline: .now() + GlaukaPerspectiveFigure.nameSeconds) { [weak self] in
        if self?.store.switchName == name { self?.store.switchName = nil }
      }
    }
  }

  func choosePerspective(_ id: String, source: String) {
    var c = store.cylinder
    c.choose(id, now: nowS)
    store.cylinder = c
    log("glauka.perspective \(id == Advisor.hostId ? "glauka" : "advisor") src=\(source)")
    persistPerspective()
    applyPerspectiveFigure(wave: source == "click" || source == "menu")
  }

  /// Runda 3 (K3): przy widgecie stoi zwierzak aktywnej perspektywy. Doradca bez arkusza (albo z błędem walidacji)
  /// — zostaje Glauka; nazwę niesie pole i menu. Po wyborze z menu raz machanie (bez Reduce Motion).
  func applyPerspectiveFigure(wave: Bool) {
    let advisor = store.perspective
    let pick = GlaukaPerspectiveFigure.pick(advisorId: advisor?.id, advisorSheet: advisor.flatMap { a in
      if let s = advisorSheets[a.id] { return s }
      let s = GlaukaAdvisorLook.sheet(a, pixelWidth: Int(GlaukaPetLayout.owl.width * 2.5))
      if s == nil { log("widget.pet sheet advisor-invalid") }
      advisorSheets[a.id] = s
      return s
    } ?? nil, hostSheet: store.hostSheet)
    if store.figureId != pick.id {
      store.figureId = pick.id
      store.sheet = pick.sheet
    } else if store.sheet == nil {
      store.sheet = pick.sheet
    }
    if wave, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      model.waveOnce(now: nowMs())
      apply()
    }
  }

  /// Wybór trwały: usługa pamięta aktywną perspektywę (`select`); menu paska idzie za nią.
  private func persistPerspective() {
    let id = store.cylinder.selectedId
    GlaukaPerspectiveMenu.shared.active = id
    loop.gallery.select(id: id) { _ in }
  }

  fileprivate func cylinderTick(_ t: Double) {
    var c = store.cylinder
    if c.tick(now: t) { store.cylinder = c }
  }

  fileprivate func mutateHandOff(voice: String?) -> String? {
    var out: String?
    mutateConversation { c in out = c.handToAdvisor(voice: voice); return [] }
    return out
  }

  fileprivate func askAdvisorFromField() {
    guard let t = mutateHandOff(voice: nil) else { return }
    askAdvisor(message: t, spoken: false)
  }

  func askAdvisor(message: String, spoken: Bool, look: GlaukaLookPayload? = nil) {
    guard let a = store.perspective else { return }
    if blockedByMissingClaude() { return }
    guard store.advice.ask(advisorId: a.id, name: a.name, now: nowMs(), fromLook: look != nil) else { return }
    let question = store.advice.question
    let words = message.split(whereSeparator: { $0.isWhitespace }).count
    log("glauka.advice ask voice=\(spoken ? 1 : 0) look=\(look == nil ? 0 : 1) words=\(words)")
    let body = GlaukaAdvice.askBody(advisorId: a.id, message: message, spoken: spoken,
                                    lang: store.conversation.inputLang, look: look)
    loop.gallery.ask(body) { [weak self] r in
      DispatchQueue.main.async {
        guard let self else { return }
        switch r {
        case let .success(o):
          log("glauka.advice ready questions=\(o.questions.count) files=\(o.files) recent=\(o.recent)")
          // Karta zamknięta albo inne pytanie w drodze: opinia nie otwiera karty i nie jest czytana na głos.
          guard self.store.advice.answered(o, question: question) else { log("glauka.advice late dropped"); return }
          if spoken, !o.say.isEmpty { _ = WidgetVoice.shared.speakGlauka(o.say, lang: self.store.conversation.inputLang) }
        case let .failure(f):
          log("glauka.advice fail \(f)")
          self.store.advice.failed(f, question: question)
        }
      }
    }
  }

  /// „Draft this with Glauka”: opinia jako materiał → istniejąca karta szkicu pod wcięciem; wysyła człowiek.
  fileprivate func draftFromAdvice(_ o: AdvisorOpinion) {
    log("glauka.draft ask origin=advice")
    store.advice.dismiss()
    let request = cardStore.card.begin(now: nowMs())
    loop.client.adviceDraft(opinionId: o.id, message: GlaukaAdvice.draftMessage(o),
                            conversationId: store.conversation.conversationId) { [weak self] r in
      DispatchQueue.main.async { self?.draftReply(r, request: request) }
    }
    loopSync()
  }
}

/// Galeria 2A: „Perspective ▸” w menu paska — włączeni doradcy (nazwy) i aktywna perspektywa.
final class GlaukaPerspectiveMenu {
  static let shared = GlaukaPerspectiveMenu()
  private(set) var advisors: [Advisor] = []
  var active: String = Advisor.hostId
  /// Brak Claude Code (z `GET /api/capabilities`): doradcy w menu paska są wyszarzeni.
  var needsClaude = false

  func update(advisors: [Advisor], active: String) { self.advisors = advisors; self.active = active }
  /// Nazwy doradców bez Glauki (układ menu dokłada „Glauka” sam); puste = brak pozycji.
  var names: [String] { advisors.filter { !$0.isHost }.map(\.name) }
  var activeName: String { advisors.first { $0.id == active }?.name ?? "Glauka" }
  func id(forName n: String) -> String? { n == "Glauka" ? Advisor.hostId : advisors.first { $0.name == n }?.id }
}

/// Klawisze pętli Look i szkicu: lokalny monitor aplikacji. Co przechodzi, rozstrzyga `GlaukaLoopKeyPolicy.routes`
/// (karta: wszystko; postać: przy pętli; inne okno: tylko Esc przy trwającym Look). Jedno spięcie dla aplikacji
/// i uprzęży (droga zdarzeń sprawdzana na prawdziwych `NSEvent`).
enum GlaukaLoopKeyRoute {
  static func install(source: @escaping (NSWindow?) -> GlaukaLoopKeyPolicy.Source,
                      state: @escaping () -> (loopShown: Bool, lookActive: Bool),
                      handle: @escaping (NSEvent) -> Bool) -> Any? {
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
      let st = state()
      let mods = !e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
      guard GlaukaLoopKeyPolicy.routes(keyCode: e.keyCode, modifiers: mods, source: source(e.window),
                                       loopShown: st.loopShown, lookActive: st.lookActive) else { return e }
      return handle(e) ? nil : e
    }
  }

  /// Budzenie karty z odpowiedzi rozmowy: co budzi, rozstrzyga `GlaukaLoopKeyPolicy.wakes` (wyłącznie lewy przycisk myszy
  /// w oknie karty). Klawiatura dana panelowi karty programowo (Look, oddanie klawiatury przez rozmowę) karty nie budzi.
  /// Zdarzenie idzie dalej.
  static func installWake(isCard: @escaping (NSWindow?) -> Bool, wake: @escaping () -> Void) -> Any? {
    NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { e in
      if let kind = wakeEvent(e.type), GlaukaLoopKeyPolicy.wakes(kind, inCard: isCard(e.window)) { wake() }
      return e
    }
  }

  static func wakeEvent(_ type: NSEvent.EventType) -> GlaukaLoopKeyPolicy.WakeEvent? {
    type == .leftMouseDown ? .leftMouseDown : nil
  }

  /// Klawisz z `NSEvent` dla karty szkicu.
  static func cardKey(_ e: NSEvent, editEmpty: Bool) -> GlaukaCardKey {
    GlaukaCardKey(keyCode: e.keyCode, isRepeat: e.isARepeat, command: e.modifierFlags.contains(.command), editEmpty: editEmpty)
  }

  /// Klawisz poza Look (część `loopKey`): Esc → `escape`, klawisz należący do karty → `apply`. true = obsłużone. Ta sama
  /// funkcja w aplikacji i w uprzęży, więc droga Entera do karty jest sprawdzana na prawdziwych `NSEvent`.
  static func cardRoute(_ e: NSEvent, edit: String, escape: () -> Void, apply: (GlaukaCardKey) -> Void) -> Bool {
    cardRoute(e, editEmpty: GlaukaCardKey.editEmpty(keyCode: e.keyCode, edit: edit), escape: escape, apply: apply)
  }

  static func cardRoute(_ e: NSEvent, editEmpty: Bool, escape: () -> Void, apply: (GlaukaCardKey) -> Void) -> Bool {
    if e.keyCode == 53 { escape(); return true }
    let k = cardKey(e, editEmpty: editEmpty)
    guard GlaukaDraftCard.owns(k) else { return false }
    apply(k)
    return true
  }
}
