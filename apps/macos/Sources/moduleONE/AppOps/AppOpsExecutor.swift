// Aplikacja jako jedyny wykonawca polecenia `modularos` (kontrakt N17 §1, §7): ramki `app.read`, `app.do`, `app.show`
// i `app.log` z host.sock. Usługa niczego nie zmienia sama i jej odpowiedź nie jest dowodem bezpieczeństwa, więc
// aplikacja liczy wszystko drugi raz u siebie. Kolejność `app.do`:
//   (a) `origin` inne niż `local` → `failed` z powodem `not-local`, bez czytania reszty ramki;
//   (b) `AgentSwitch.enabled` fałszywe → `failed` z powodem `switch-off`, niezależnie od tego, co twierdzi usługa;
//   (c) klasa każdej pozycji z `AgentOperations.spec` (pole `ask` może ją tylko podnieść); klucz spoza słownika,
//       `secret`, `person-only` i `status` → odmowa; wartość spoza `values` / `min`…`max` / `pattern` → odmowa;
//       `agentValues` wiąże każdego wołającego poza `terminal`;
//   (d) pozycja wymagająca pytania jest jedyna w paczce i idzie przez `AppAskPresenting`; wykonanie następuje tylko
//       po kliknięciu przycisku karty (i przy wciąż włączonym przełączniku); `declined`, `timeout`, `busy`,
//       `no-notch` niczego nie zmieniają;
//   (e) wykonanie wyczerpującym `switch` po `AgentOpKey` (bez `default`) przez `SettingsApply` i wiązania aplikacji;
//       paczka w całości albo wcale: po błędzie w środku już zastosowane pozycje wracają do wartości sprzed wywołania;
//   (f) `applied` dopiero po odczycie stanu po zmianie (odczyt różny od żądanej wartości = cofnięcie i `failed`);
//       zmiana ze skutkiem asynchronicznym (Multiplayer, wejście z Tailscale) czeka na niego w `apply`,
//       zanim padnie ten odczyt; każde `failed` niesie przyczynę z zamkniętej listy `AppOpsCause` (ramka i dziennik);
//   (g) po `applied` szara linia przy wcięciu (`AgentCopy.trail`, bez wartości `personal`, `secret` i tekstu) i wpis
//       w dzienniku aplikacji (`AgentChangeStore`), do którego trafiają też `declined` i `timeout`.
// Parowanie linkiem z polecenia: „Allow” na karcie `do multiplayer.invite` włącza Multiplayer (wejście pilnuje strażnik
// `MultiplayerServeGuard`), robi link i kopiuje go do schowka (gest człowieka); `do multiplayer.join` stawia kartę „Paste link”, schowek
// czyta dopiero jej kliknięcie, potem karta „Connect with <nazwa>?” z Makiem z linku i dołączenie po „Connect”. Bez obu
// kliknięć nic nie wychodzi; wynik ramki to tylko klasa (`applied`, `declined`, `timeout`, przyczyny `no-link`,
// `not-ready`), nigdy link, nazwa ani host.
// `app.show` niczego nie zmienia i przy wyłączonym przełączniku też jest odrzucane (`AppShow`). `app.read` oddaje
// wartości z magazynów aplikacji i usługi; `secret` wychodzi wyłącznie jako `set` / `not set`. Link zaproszenia,
// hasła i klucze nie trafiają do wyniku, dziennika ani schowka. Żadna gałąź nie zapisuje zgody na dawne prompty
// (tę daje człowiek w oknie aplikacji). Logika na wątku głównym; log tylko klasami.
// Klucze `session.*` działają wyłącznie na sesji wołającego: cel to `from.sid` z ramki (sesja z werdyktu usługi),
// nigdy wartość pary; ramka bez sesji albo od człowieka w Terminalu → `failed` z powodem `no-session`. Wykonuje je
// lista przy wcięciu (`AppOpsListState`: przypięcie = Follow `agent:<sesja>`, „Show” ukrytej sesji, „clear finished”,
// „Show” wszystkich ukrytych), a `session.place` liczy `WidgetSessionPlaces` z modelu, który rysuje listę.
// Środowisko pracy (`mac.*`) to wyłącznie fakty z zamkniętej listy (`AgentWorkplace`: program jest albo go nie ma,
// liczby sesji według klienta) i stany zgód; żadnych ścieżek, wersji, nazw projektów ani tytułów sesji. Stan Tailscale
// pochodzi z pamięci ostatniego sprawdzenia (`TailscaleStatusCache`), więc odczyt nie czeka na `tailscale` dłużej niż
// `tailscaleWaitMs`. `plus.add-context` zapisuje to samo ustawienie co pole wyboru przy „+” (sterownik `PlusAgentDriver`); otwartego pola
// nie zmienia, bo od pola wyboru zależy, co robi Enter pod ręką człowieka. Plik „What your superagent knows”
// (`agents.superagent-file*`) to sam stan (rodzaj, rozmiar w KB, dni od zmiany, `AppOpsSuperagentFile`): treść pliku nigdy
// nie trafia do wyniku.
import AppKit
import MOCore

// MARK: - zależności wykonawcy

/// Odczyt i zmiana ustawień w imieniu polecenia (w aplikacji `AppOpsSettingsBackend`, w testach atrapa).
protocol AppOpsBackend: AnyObject {
  /// Bieżące wartości kluczy w postaci z listy operacji; klucz bez odczytu = brak w słowniku. `done` na wątku głównym.
  func read(_ keys: [AgentOpKey], done: @escaping ([AgentOpKey: String]) -> Void)
  /// Odczyt z sesją wołającego dla kluczy `session.*` (nil = bez sesji: takie klucze bez wartości).
  func read(_ keys: [AgentOpKey], session: String?, done: @escaping ([AgentOpKey: String]) -> Void)
  /// Odmowa pozycji przed wykonaniem (np. pełny limit przypięć); nil = można wykonać.
  func refusal(_ change: AppOpsChange) -> AppOpsReason?
  /// Jedna zmiana (`value` już sprawdzone z listą; dla akcji pusta). `done(true)` = warstwa pod spodem przyjęła.
  func apply(_ change: AppOpsChange, done: @escaping (Bool) -> Void)
  /// Warunek wstępny pozycji z pytaniem, sprawdzany przed kartą (false = i tak by się nie udało, karta nie staje).
  func ready(_ change: AppOpsChange) -> Bool
  /// Jedna zmiana z przyczyną porażki: `done(nil)` = warstwa pod spodem przyjęła, inaczej przyczyna z listy.
  func change(_ change: AppOpsChange, done: @escaping (AppOpsCause?) -> Void)
  /// Przyczyna niespełnionego warunku wstępnego (`ready` = false).
  func notReadyCause(_ change: AppOpsChange) -> AppOpsCause
  /// `multiplayer.join` po kliknięciu „Paste link”: schowek czytany dopiero teraz. Link zostaje w aplikacji pod kluczem
  /// tego wywołania (`call`, do `join(call:…)`), na kartę idą nazwa i Mac z niego albo zdanie o schowku bez linku.
  /// Kolejne „Paste link” tego samego wywołania zastępuje jego link; link innego wywołania zostaje.
  func pasteJoin(call: String) -> AppOpsJoinPaste
  /// Karta „Connect with” wywołania `call` zeszła bez kliknięcia (albo minął termin): jego link znika z pamięci.
  func forgetJoin(call: String)
  /// „Connect” na karcie wywołania `call`: dołączenie wyłącznie linkiem tego wywołania i tylko wtedy, gdy daje tę samą
  /// nazwę i tego samego Maca, które pokazała karta (`name`, `host`); inaczej `no-link` i nic nie wychodzi.
  func join(call: String, name: String, host: String, done: @escaping (AppOpsCause?) -> Void)
  /// To samo z `alive`: dołączenie czekające w kolejce rusza tylko wtedy, gdy wywołanie nadal żyje (termin nie minął,
  /// nic go nie anulowało); inaczej wynik terminu (`deadline`) bez łączenia.
  func join(call: String, name: String, host: String, alive: @escaping () -> Bool, done: @escaping (AppOpsCause?) -> Void)
}

/// Link, którym dołącza „Connect” jednego wywołania `multiplayer.join`: klucz wywołania i nazwa z Makiem z karty.
struct AppOpsJoinTarget: Equatable {
  var call: String
  var name: String
  var host: String
}

/// Schowek po kliknięciu „Paste link” (`multiplayer.join`).
enum AppOpsJoinPaste: Equatable {
  /// Link: nazwa i Mac z niego, `turnsOn` = „Connect” włączy Multiplayer albo „Let people reach this Mac”.
  case connect(name: String, host: String, turnsOn: Bool)
  /// Bez linku do użycia: zdanie z `MultiplayerInviteModel.Copy.terminalRetryReasons`.
  case noLink(String)
}

extension AppOpsBackend {
  func ready(_ change: AppOpsChange) -> Bool { true }
  func change(_ change: AppOpsChange, done: @escaping (AppOpsCause?) -> Void) { apply(change) { done($0 ? nil : .applyError) } }
  func notReadyCause(_ change: AppOpsChange) -> AppOpsCause { .notAvailable }
  func read(_ keys: [AgentOpKey], session: String?, done: @escaping ([AgentOpKey: String]) -> Void) { read(keys, done: done) }
  func refusal(_ change: AppOpsChange) -> AppOpsReason? { nil }
  func pasteJoin(call: String) -> AppOpsJoinPaste { .noLink(MultiplayerInviteModel.Copy.terminalNoLink) }
  func forgetJoin(call: String) {}
  func join(call: String, name: String, host: String, done: @escaping (AppOpsCause?) -> Void) { done(.noLink) }
  func join(call: String, name: String, host: String, alive: @escaping () -> Bool, done: @escaping (AppOpsCause?) -> Void) {
    join(call: call, name: name, host: host, done: done)
  }
}

final class AppOpsExecutor: AppOpsHandling {
  static let shared = AppOpsExecutor()

  var backend: AppOpsBackend
  /// Przełącznik sterowania przez agenta (wiersz i znacznik gestu); sprawdzany przed każdą zmianą i każdym `show`.
  var switchOn: () -> Bool
  /// Kto pokazuje kartę pytania (nil = nie ma gdzie zapytać: `no-notch`).
  var presenter: () -> AppAskPresenting?
  /// Szara linia śladu po zastosowanej zmianie (tekst składa `AppAskTrailLine` wyłącznie z `AgentCopy.trail`).
  var trail: (AppAskTrailLine) -> Void
  var changes: AgentChangeLogging
  var show: AppShow
  var now: () -> Date
  /// Najdłużej trwa jedno `app.do` (usługa czeka 135 s); po tym czasie odpowiedź `failed` i żadna dalsza zmiana.
  var doDeadline: TimeInterval = 130
  /// Zegar terminu w ms: ten sam zegar ciągły co karta pytania (biegnie także w czasie uśpienia Maca, jak termin
  /// usługi). Sprawdzany w każdym kroku, więc krok po wybudzeniu za terminem niczego już nie stosuje.
  var clockMs: () -> Int = { WidgetController.askClockMs() }
  /// Licznik wywołań (klucz linku `multiplayer.join` jednego wywołania).
  private var joinSeq = 0
  /// Planuje zadanie terminu `app.do` czasem ściennym, który też biegnie we śnie (testy wywołują je same). Zadanie
  /// sprawdza `clockMs` i przed terminem planuje się ponownie na pozostały czas.
  var scheduleDeadline: (TimeInterval, DispatchWorkItem) -> Void = { s, item in
    DispatchQueue.main.asyncAfter(wallDeadline: .now() + s, execute: item)
  }

  init(backend: AppOpsBackend = AppOpsSettingsBackend.shared,
       switchOn: @escaping () -> Bool = { AgentSwitch.standard.enabled },
       presenter: @escaping () -> AppAskPresenting? = { WidgetController.shared },
       trail: ((AppAskTrailLine) -> Void)? = nil,
       changes: AgentChangeLogging = AgentChangeStore.app,
       show: AppShow = AppShow(),
       now: @escaping () -> Date = Date.init) {
    self.backend = backend
    self.switchOn = switchOn
    self.presenter = presenter
    self.changes = changes
    self.show = show
    self.now = now
    self.trail = { _ in }
    self.trail = trail ?? { [weak self] line in self?.presenter()?.showTrail(line) }
  }

  // MARK: ramka

  /// Wywołanie z kolejki klienta host.sock: cała praca na wątku głównym, odpowiedź dokładnie raz.
  func handle(_ frame: AppOpsFrame, reply: @escaping (AppOpsReply) -> Void) {
    let op = frame.op
    let args = frame.argsObject
    DispatchQueue.main.async { [weak self] in
      guard let self else { return reply(.failure("unsupported")) }
      self.run(op, args: args, reply: reply)
    }
  }

  /// Ta sama droga bez kolejki (testy, wątek główny). `modularos show/do` to jawne polecenie człowieka (wprost albo
  /// przez agenta, którego prowadzi): okno z niego wychodzi na wierzch z klawiaturą (`WindowRaiseCause.command`).
  func run(_ op: String, args: Any?, reply: @escaping (AppOpsReply) -> Void) {
    switch op {
    case AppOpsWire.readOp: read(args, reply: reply)
    case AppOpsWire.doOp: WindowRegistry.shared.raising(.command, source: .terminal) { change(args, reply: reply) }
    case AppOpsWire.showOp: WindowRegistry.shared.raising(.command, source: .terminal) { showScreen(args, reply: reply) }
    case AppOpsWire.logOp: reply(.value(AgentChangeLog.logValue(changes.recent(limit: AgentChangeLog.wireLimit))))
    default: reply(.failure("unsupported"))
    }
  }

  // MARK: app.read

  private func read(_ args: Any?, reply: @escaping (AppOpsReply) -> Void) {
    switch AppOpsWire.parseRead(args: args) {
    case let .failure(p): reply(.failure(AppOpsWire.badArgs(p)))
    case let .success(keys):
      // Sesja wołającego tylko z ramki (`from.sid`); klucze `session.*` bez sesji zostają bez wartości.
      let session = AppOpsWire.readCaller(args: args)?.session
      backend.read(keys, session: session) { values in
        var out: [AgentOpKey: String?] = [:]
        for k in keys where AgentOperations.spec(k).kind != .do && (session != nil || !k.actsOnCallerSession) { out[k] = values[k] }
        log("agent.read n=\(keys.count)")
        reply(.value(AppOpsWire.readValue(out)))
      }
    }
  }

  // MARK: app.show

  private func showScreen(_ args: Any?, reply: @escaping (AppOpsReply) -> Void) {
    guard switchOn() else {
      log("agent.show switch-off")
      return reply(.value(AppOpsWire.showValue("failed", reason: .switchOff)))
    }
    switch AppOpsWire.parseShow(args: args) {
    case let .failure(p): reply(.failure(AppOpsWire.badArgs(p)))
    case let .success(r):
      let out = show.show(r)
      log("agent.show \(r.screen) \(out.result)")
      reply(.value(AppOpsWire.showValue(out.result, reason: out.reason)))
    }
  }

  // MARK: app.do

  /// Klasa pozycji policzona w aplikacji (bez udziału usługi).
  enum Refusal: Error, Equatable { case badKey, badValue, agentValue }

  /// Wartość po sprawdzeniu z listą: nil = odmowa. Akcja przyjmuje `""` albo `"run"` i dalej idzie jako `""`.
  static func check(_ c: AppOpsChange, caller: AgentCaller) -> Result<String, Refusal> {
    let spec = AgentOperations.spec(c.key)
    switch spec.opClass {
    case .secret, .personOnly: return .failure(.badKey)
    case .local, .exposes: break
    }
    switch spec.kind {
    case .status: return .failure(.badKey)
    case .do:
      return c.value == "" || c.value == "run" ? .success("") : .failure(.badValue)
    case .set:
      guard valid(spec, c.value) else { return .failure(.badValue) }
      if caller != .terminal, !spec.agentValues.isEmpty, !spec.agentValues.contains(c.value) { return .failure(.agentValue) }
      return .success(c.value)
    }
  }

  static func valid(_ spec: AgentOpSpec, _ v: String) -> Bool {
    switch spec.type {
    case .enum?: return spec.values.contains(v)
    case .int?:
      guard let n = Int(v), String(n) == v else { return false }
      if let lo = spec.min, n < lo { return false }
      if let hi = spec.max, n > hi { return false }
      return spec.values.isEmpty || spec.values.contains(v)
    case .text?:
      if v.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) {
        return false
      }
      if let hi = spec.max, v.count > hi { return false }
      if let p = spec.pattern {
        guard let re = try? NSRegularExpression(pattern: "^(?:" + p + ")$") else { return false }
        return re.firstMatch(in: v, range: NSRange(v.startIndex..., in: v)) != nil
      }
      return true
    case nil: return false
    }
  }

  /// Pozycja wymaga pytania aplikacji: klasa z listy (`needsAsk`) albo prośba usługi przy pozycji z kartą.
  static func needsAsk(_ c: AppOpsChange, value: String, serviceAsked: Bool) -> Bool {
    let spec = AgentOperations.spec(c.key)
    if spec.needsAsk(value) { return true }
    return serviceAsked && spec.card != nil && spec.button != nil
  }

  /// Nazwa folderu z ramki do karty: bez znaków sterujących i znaków kierunku pisma, najwyżej `AgentCopy.folderMax`.
  static func cleanFolder(_ raw: String) -> String {
    let bidi = Set<UInt32>([0x200E, 0x200F, 0x061C]).union(0x202A...0x202E).union(0x2066...0x2069)
    let kept = raw.unicodeScalars.filter { s in
      let cat = s.properties.generalCategory
      return cat != .control && cat != .format && !bidi.contains(s.value) && cat != .lineSeparator && cat != .paragraphSeparator
    }
    return AgentCopy.folderLine(String(String.UnicodeScalarView(kept)))
  }

  private func change(_ args: Any?, reply: @escaping (AppOpsReply) -> Void) {
    var replied = false
    let once: (AppOpsReply) -> Void = { r in
      guard !replied else { return }
      replied = true
      reply(r)
    }
    func fail(_ reason: AppOpsReason?, _ result: AppOpsResult = .failed, cause: AppOpsCause? = nil) {
      once(.value(AppOpsWire.doValue(result, results: [], reason: reason, cause: cause)))
    }
    guard let a = args as? [String: Any] else { return once(.failure(AppOpsWire.badArgs(.shape))) }
    // (a) Zmiana tylko z tego Maca.
    guard (a["origin"] as? String) == "local" else {
      log("agent.do not-local")
      return fail(.notLocal)
    }
    // (b) Przełącznik aplikacji, nie słowo usługi.
    guard switchOn() else {
      log("agent.do switch-off")
      return fail(.switchOff)
    }
    let req: AppOpsDoRequest
    switch AppOpsWire.parseDo(args: a) {
    case let .failure(p): return once(.failure(AppOpsWire.badArgs(p)))
    case let .success(r): req = r
    }
    // Zgłoszenie agenta: osobna droga bez pytania (AppReport.swift).
    if Self.isReport(req) { return acceptReport(req, fail: { fail($0) }, done: once) }
    // (c) Klasa i wartość każdej pozycji.
    var checked: [AppOpsChange] = []
    var asks: [Int] = []
    for (i, c) in req.changes.enumerated() {
      // Klucz sesji: cel wyłącznie z ramki (sesja agenta z werdyktu usługi), nigdy z pary.
      let session = c.key.actsOnCallerSession ? req.from.session : nil
      if c.key.actsOnCallerSession, session == nil {
        log("agent.do no-session")
        return fail(.noSession)
      }
      switch Self.check(c, caller: req.from.agent) {
      case let .failure(r):
        log("agent.do refused \(r)")
        switch r {
        case .badKey: return fail(.badKey)
        case .badValue: return fail(.badValue)
        case .agentValue: return fail(.agentValue)
        }
      case let .success(v):
        let ch = AppOpsChange(key: c.key, value: v, session: session)
        if let r = backend.refusal(ch) {
          log("agent.do refused \(r.rawValue)")
          return fail(r)
        }
        if Self.needsAsk(ch, value: v, serviceAsked: req.ask) { asks.append(i) }
        checked.append(ch)
      }
    }
    // Usługa prosi o pytanie, a w paczce nie ma pozycji z kartą: nie ma czym zapytać, więc nic się nie zmienia.
    if req.ask && asks.isEmpty { return fail(.oneExposes) }
    // (d) Pozycja z pytaniem zawsze sama.
    if !asks.isEmpty && checked.count != 1 { return fail(.oneExposes) }
    // Warunek wstępny przed kartą: człowiek nie klika w coś, co i tak się nie uda (bez restartu do zrobienia, bez
    // gotowej aktualizacji, przy wyłączonym dodatku Phone albo Multiplayer).
    if let i = asks.first, !backend.ready(checked[i]) {
      let why = backend.notReadyCause(checked[i])
      log("agent.do not-ready \(checked[i].key.rawValue) \(why.rawValue)")
      return fail(.applyFailed, cause: why)
    }
    // Po terminie usługa już zgłosiła brak odpowiedzi: od tej chwili nic się nie stosuje, a to, co zdążyło wejść,
    // wraca do stanu sprzed wywołania. Wynik w dzienniku (jeden na pozycję paczki) i odpowiedź pochodzą wtedy
    // wyłącznie z terminu. Termin przychodzi z zaplanowanego zadania albo z zegara ciągłego w najbliższym kroku.
    let run = AppOpsRun(deadlineMs: clockMs() + Int(doDeadline * 1000), clock: clockMs)
    // Klucz linku `multiplayer.join` tego wywołania: link ze schowka żyje pod nim, karty niosą go w swoim `id`.
    joinSeq += 1
    let joinCall = "\(req.id)#\(joinSeq)"
    let joins = checked.contains { $0.key == .multiplayerJoin }
    let expire = { [weak self] in
      guard !replied, !run.cancelled else { return }
      run.cancelled = true
      if joins { self?.backend.forgetJoin(call: joinCall) }
      log("agent.do deadline")
      self?.record(checked, req.from.agent, .failed, cause: .deadline)
      fail(.applyFailed, cause: .deadline)
    }
    run.expire = expire
    // Zadanie terminu chodzi czasem ściennym (rusza też po wybudzeniu), ale o terminie rozstrzyga zegar ciągły:
    // przestawiony zegar systemowy albo korekta czasu uruchamia je za wcześnie, więc wtedy planuje się od nowa na
    // pozostały czas i niczego nie kończy.
    var deadline: DispatchWorkItem?
    func arm(_ seconds: TimeInterval) {
      let item = DispatchWorkItem {
        guard !replied, !run.cancelled else { deadline = nil; return }
        let left = run.deadlineMs - run.clock()
        guard left <= 0 else {
          log("agent.do deadline-early")
          return arm(TimeInterval(left) / 1000)
        }
        deadline = nil
        expire()
      }
      deadline = item
      scheduleDeadline(seconds, item)
    }
    arm(doDeadline)
    // Jedyne wyjście każdej gałęzi: po terminie ani odpowiedź, ani jej wpis w dzienniku i linia śladu (`commit`).
    let finish: AppOpsFinish = { r, commit in
      deadline?.cancel()
      deadline = nil
      guard !run.cancelled else { return log("agent.do after-deadline finish") }
      commit()
      once(r)
    }
    guard let only = asks.first.map({ checked[$0] }) else {
      execute(checked, caller: req.from.agent, run: run, reply: finish)
      return
    }
    guard let p = presenter() else {
      return finish(.value(AppOpsWire.doValue(.noNotch, results: [], reason: nil))) { [weak self] in
        self?.record(checked, req.from.agent, .noNotch)
      }
    }
    var from = req.from
    from.folder = Self.cleanFolder(from.folder)
    var ask = AppAsk(id: req.id, from: from, spec: AgentOperations.spec(only.key))
    // Parowanie linkiem: po kliknięciu jest jeszcze praca (link, druga karta, dołączenie), więc karta stoi krócej.
    if only.key == .multiplayerJoin { ask.seconds = Self.joinPasteSeconds }
    if only.key == .multiplayerInvite { ask.seconds = Self.inviteAskSeconds }
    log("agent.do ask \(only.key.rawValue)")
    p.ask(ask) { [weak self] answer in
      let go = {
        // Odpowiedź karty po terminie: wynik i wpis już poszły, kliknięcie niczego nie zmienia.
        guard !run.over else { return log("agent.do answer-after-deadline") }
        guard let self else { return finish(.value(AppOpsWire.doValue(.failed, results: [], reason: nil, cause: .applyError))) {} }
        if let out = Self.askOutcome(answer) {
          return finish(.value(AppOpsWire.doValue(out.result, results: [], reason: out.reason))) {
            if out.result == .declined || out.result == .timeout { self.record(checked, req.from.agent, out.result) }
          }
        }
        // Kliknięcie: przełącznik mógł się zmienić w czasie karty.
        guard self.switchOn() else { return finish(.value(AppOpsWire.doValue(.failed, results: [], reason: .switchOff))) {} }
        if only.key == .multiplayerJoin {
          return self.joinSteps(p, from: from, checked: checked, run: run, finish: finish, tries: 1, call: joinCall)
        }
        self.execute(checked, caller: req.from.agent, run: run, reply: finish)
      }
      if Thread.isMainThread { go() } else { DispatchQueue.main.async(execute: go) }
    }
  }

  /// Karta „Paste link” (`multiplayer.join`) stoi najwyżej tyle sekund.
  static let joinPasteSeconds = 45
  /// Karta `do multiplayer.invite` stoi najwyżej tyle sekund (potem link i schowek, `AppOpsSettingsBackend.inviteLimit`).
  static let inviteAskSeconds = 90
  /// Tyle sekund terminu zostaje po karcie „Connect with” na samo dołączenie (`AppOpsSettingsBackend.joinLimit` i odczyt).
  static let joinWorkSeconds = 25
  /// Najkrótsza karta „Connect with”, jaka ma sens; mniej czasu = `timeout` bez karty.
  static let joinMinSeconds = 10
  /// Najwięcej kart „Paste link” jednego wywołania (pierwsza i ponowienia po schowku bez linku).
  static let joinTries = 3

  /// `multiplayer.join` po kliknięciu „Paste link”: schowek dopiero teraz. Link → karta „Connect with <nazwa>?” z Makiem
  /// z linku i tym, co „Connect” włączy; dołączenie wyłącznie po jej kliknięciu. Bez linku → karta z jednym zdaniem
  /// i „Paste link” jeszcze raz; po „Not now”, terminie albo `joinTries` kartach wynik `failed` z przyczyną `no-link`.
  /// Karta „Connect with” bez kliknięcia: `declined` / `timeout`, link znika z pamięci, nic nie wychodzi.
  private func joinSteps(_ p: AppAskPresenting, from: AppOpsCaller, checked: [AppOpsChange], run: AppOpsRun,
                         finish: @escaping AppOpsFinish, tries: Int, call: String) {
    guard !run.over else { return log("agent.do after-deadline join") }
    let caller = from.agent
    let left = (run.deadlineMs - run.clock()) / 1000 - Self.joinWorkSeconds
    let noLink = { [weak self] in
      finish(.value(AppOpsWire.doValue(.failed, results: [], reason: .applyFailed, cause: .noLink))) {
        self?.record(checked, caller, .failed, cause: .noLink)
      }
    }
    let paste = backend.pasteJoin(call: call)
    if case .noLink = paste, tries >= Self.joinTries { log("agent.do join no-link"); return noLink() }
    guard left >= Self.joinMinSeconds else {
      backend.forgetJoin(call: call)
      log("agent.do join no-time")
      return finish(.value(AppOpsWire.doValue(.timeout, results: [], reason: nil))) { [weak self] in
        self?.record(checked, caller, .timeout)
      }
    }
    // Id karty niesie klucz wywołania: dwa równoległe `multiplayer.join` nigdy nie mają karty o tym samym id.
    let base = "join:\(call)"
    switch paste {
    case let .noLink(reason):
      log("agent.do join retry")
      let card = AppAsk(joinRetryId: "\(base)-paste-\(tries)", from: from, reason: reason, seconds: left)
      p.ask(card) { [weak self] answer in
        let go = {
          guard let self, !run.over else { return }
          guard answer == .clicked else { log("agent.do join no-link \(answer.rawValue)"); return noLink() }
          guard self.switchOn() else { return finish(.value(AppOpsWire.doValue(.failed, results: [], reason: .switchOff))) {} }
          self.joinSteps(p, from: from, checked: checked, run: run, finish: finish, tries: tries + 1, call: call)
        }
        if Thread.isMainThread { go() } else { DispatchQueue.main.async(execute: go) }
      }
    case let .connect(name, host, turnsOn):
      log("agent.do join card")
      let card = AppAsk(joinConnectId: "\(base)-connect", from: from, name: name, host: host, turnsOn: turnsOn, seconds: left)
      p.ask(card) { [weak self] answer in
        let go = {
          guard let self else { return }
          guard !run.over else { self.backend.forgetJoin(call: call); return log("agent.do answer-after-deadline") }
          if let out = Self.askOutcome(answer) {
            self.backend.forgetJoin(call: call)
            return finish(.value(AppOpsWire.doValue(out.result, results: [], reason: out.reason))) {
              if out.result == .declined || out.result == .timeout { self.record(checked, caller, out.result) }
            }
          }
          guard self.switchOn() else {
            self.backend.forgetJoin(call: call)
            return finish(.value(AppOpsWire.doValue(.failed, results: [], reason: .switchOff))) {}
          }
          // Dołączenie dokładnie linkiem tej karty: klucz wywołania i nazwa z Makiem, które karta pokazała.
          self.execute(checked, caller: caller, run: run, reply: finish,
                       join: AppOpsJoinTarget(call: call, name: name, host: host))
        }
        if Thread.isMainThread { go() } else { DispatchQueue.main.async(execute: go) }
      }
    }
  }

  /// Odpowiedź karty jako wynik (nil = kliknięcie przycisku, zmiana idzie dalej). Odmowa w oknie po „Not now” to
  /// `cooling-down` (nikt wtedy nie kliknął), pełna kolejka to `busy`.
  static func askOutcome(_ a: AppAskAnswer) -> (result: AppOpsResult, reason: AppOpsReason?)? {
    switch a {
    case .clicked: return nil
    case .notNow: return (.declined, nil)
    case .coolingDown: return (.declined, .coolingDown)
    case .timeout: return (.timeout, nil)
    case .busy: return (.busy, .queueFull)
    case .noNotch: return (.noNotch, nil)
    }
  }

  // MARK: (e) wykonanie, (f) odczyt, (g) ślad

  private func execute(_ list: [AppOpsChange], caller: AgentCaller, run: AppOpsRun,
                       reply: @escaping AppOpsFinish, join: AppOpsJoinTarget? = nil) {
    guard !run.over else { return log("agent.do after-deadline") }
    let keys = list.map(\.key)
    backend.read(keys, session: Self.session(of: list)) { [weak self] before in
      guard let self, !run.over else { return log("agent.do after-deadline") }
      // Paczka kilku zmian musi mieć dokąd wrócić: bez odczytu wartości sprzed zmiany nic się nie zmienia.
      if list.count > 1, list.contains(where: { AgentOperations.spec($0.key).kind == .set && before[$0.key] == nil }) {
        log("agent.do no-before")
        return reply(.value(AppOpsWire.doValue(.failed, results: [], reason: .applyFailed, cause: .noReading))) {}
      }
      self.step(list, index: 0, before: before, caller: caller, run: run, reply: reply, join: join)
    }
  }

  private func step(_ list: [AppOpsChange], index: Int, before: [AgentOpKey: String], caller: AgentCaller,
                    run: AppOpsRun, reply: @escaping AppOpsFinish, join: AppOpsJoinTarget? = nil) {
    // Termin minął między krokami (także we śnie Maca): zastosowane dotąd pozycje wracają, bez wpisu i odpowiedzi.
    if run.over {
      log("agent.do after-deadline step=\(index)")
      return rollBack(Array(list[..<index]), before: before) {}
    }
    guard index < list.count else { return verify(list, before: before, caller: caller, run: run, reply: reply) }
    let one: (@escaping (AppOpsCause?) -> Void) -> Void = { [backend] done in
      if list[index].key == .multiplayerJoin, let j = join {
        backend.join(call: j.call, name: j.name, host: j.host, alive: { !run.over }, done: done)
      } else {
        backend.change(list[index], done: done)
      }
    }
    one { [weak self] cause in
      guard let self else { return }
      guard let cause else {
        return self.step(list, index: index + 1, before: before, caller: caller, run: run, reply: reply, join: join)
      }
      if run.over { return self.rollBack(Array(list[..<index]), before: before) {} }
      log("agent.do apply-failed \(list[index].key.rawValue) \(cause.rawValue)")
      // Pozycja, która się nie udała, nie jest cofana (np. pęk kluczy czeka na człowieka: przełącznik zostaje).
      self.rollBack(Array(list[..<index]), before: before) {
        reply(.value(AppOpsWire.doValue(.failed, results: [], reason: .applyFailed, cause: cause))) {
          self.record(list, caller, .failed, cause: cause)
        }
      }
    }
  }

  private func verify(_ list: [AppOpsChange], before: [AgentOpKey: String], caller: AgentCaller, run: AppOpsRun,
                      reply: @escaping AppOpsFinish) {
    backend.read(list.map(\.key), session: Self.session(of: list)) { [weak self] after in
      guard let self else { return }
      // Termin minął w czasie odczytu (także we śnie Maca): cała paczka wraca; wynik zostaje ten z terminu.
      if run.over {
        log("agent.do after-deadline verify")
        return self.rollBack(list, before: before) {
          reply(.value(AppOpsWire.doValue(.failed, results: [], reason: .applyFailed, cause: .deadline))) {
            self.record(list, caller, .failed, cause: .deadline)
          }
        }
      }
      let wrong = list.filter { c in AgentOperations.spec(c.key).kind == .set && after[c.key] != c.value }
      guard wrong.isEmpty else {
        log("agent.do not-confirmed n=\(wrong.count)")
        return self.rollBack(list, before: before) {
          reply(.value(AppOpsWire.doValue(.failed, results: [], reason: .applyFailed, cause: .notConfirmed))) {
            self.record(list, caller, .failed, cause: .notConfirmed)
          }
        }
      }
      var results: [(key: AgentOpKey, result: AppOpsResult, undo: String?)] = []
      for c in list {
        let spec = AgentOperations.spec(c.key)
        var undo: String?
        if spec.kind == .set, spec.value == .plain, let b = before[c.key], b != c.value { undo = "modularos set \(c.key.rawValue)=\(b)" }
        // Linia undo tylko taka, jaką ten wołający może wykonać (np. agent nie ukrywa sesji z powrotem).
        if caller != .terminal, !spec.agentValues.isEmpty, let b = before[c.key], !spec.agentValues.contains(b) { undo = nil }
        results.append((c.key, .applied, undo))
      }
      reply(.value(AppOpsWire.doValue(.applied, results: results))) {
        for c in list { self.trail(AppAskTrailLine(caller: caller, key: c.key, value: c.value)) }
        self.record(list, caller, .applied)
        log("agent.do applied n=\(list.count)")
      }
    }
  }

  /// Zastosowane pozycje wracają w odwrotnej kolejności do wartości sprzed wywołania (akcji cofnąć się nie da).
  private func rollBack(_ done: [AppOpsChange], before: [AgentOpKey: String], then: @escaping () -> Void) {
    var rest = Array(done.reversed()).filter { AgentOperations.spec($0.key).kind == .set && before[$0.key] != nil }
    func next() {
      guard !rest.isEmpty else { return then() }
      let c = rest.removeFirst()
      backend.apply(AppOpsChange(key: c.key, value: before[c.key]!, session: c.session)) { ok in
        if !ok { log("agent.do rollback-failed \(c.key.rawValue)") }
        next()
      }
    }
    next()
  }

  /// Sesja wołającego paczki (klucze `session.*` niosą tę samą, wziętą z ramki).
  static func session(of list: [AppOpsChange]) -> String? { list.lazy.compactMap(\.session).first }

  /// Szara linia: zdanie `AppAskTrailLine.text` (etykieta z listy, wartość tylko dla zmiany `plain`; akcja bez „to …”).
  static func trailText(_ caller: AgentCaller, _ c: AppOpsChange) -> String {
    AppAskTrailLine(caller: caller, key: c.key, value: c.value).text
  }

  private func record(_ list: [AppOpsChange], _ caller: AgentCaller, _ result: AppOpsResult, cause: AppOpsCause? = nil) {
    let at = now()
    for c in list {
      changes.append(AgentChangeStore.entry(at: at, agent: caller, key: c.key, value: c.value, result: result, cause: cause))
    }
  }
}

/// Wyjście gałęzi `app.do`: odpowiedź i to, co ma się stać razem z nią (wpis w dzienniku, linia śladu).
typealias AppOpsFinish = (AppOpsReply, _ commit: @escaping () -> Void) -> Void

/// Jedno `app.do`: po terminie `cancelled` zatrzymuje każdy następny krok.
final class AppOpsRun {
  var cancelled = false
  /// Termin zegarem ciągłym (ms); `expire` zgłasza go tak samo jak zaplanowane zadanie terminu.
  let deadlineMs: Int
  let clock: () -> Int
  var expire: () -> Void = {}

  init(deadlineMs: Int = .max, clock: @escaping () -> Int = { 0 }) {
    self.deadlineMs = deadlineMs
    self.clock = clock
  }

  /// Termin minął: flaga z zadania terminu albo zegar ciągły za terminem (np. krok tuż po wybudzeniu Maca, zanim
  /// zadanie terminu zdążyło ruszyć). Zegar za terminem zgłasza termin od razu (`expire`).
  var over: Bool {
    if !cancelled, clock() >= deadlineMs { expire() }
    return cancelled
  }
}

// MARK: - wartości ustawień

/// Stan aplikacji i usługi, z którego składa się odczyt kluczy (nil = nie odczytano).
struct AppOpsSnapshot {
  var widget: WidgetSettings?
  var plugins: [PluginID: Bool] = [:]
  var dots: WidgetDotsSetting?
  var rules: NotificationRules?
  var glaukaComments: Bool?
  var journal: Bool?
  var terminalAppSend: Bool?
  var language: String?
  var ownerName: String?
  var models: ModelsSnapshot?
  var superagent: SuperagentSettings?
  var neverSendImages: Bool?
  var loginItem: Bool?
  var agentRow: Bool?
  var installedByGesture: Bool?
  var pastPromptsAllowed: Bool?
  var hooks: HooksState?
  var voiceKey: Bool?
  var voiceKeySuperagent: Bool?
  var remote: RemoteSnapshot?
  var multiplayerOn: Bool?
  var multiplayer: MultiplayerStatus?
  var reach: Bool?
  var inviteMade: Bool?
  /// Prośba o parę albo kod czeka na decyzję człowieka na tym Macu (`multiplayer.confirm`).
  var confirmWaiting: Bool?
  /// Zaproszenie z tego Maca czeka na drugą stronę (`multiplayer.pair`).
  var pairWaiting: Bool?
  /// Liczby par według listy i stanu (`multiplayer.macs.*`, `multiplayer.people.*`); nil = nie odczytano albo
  /// Multiplayer wyłączony.
  var pairs: MultiplayerRead.Pairs?
  /// Etap 5: para z nowym kluczem czeka na „Trust new key” (`multiplayer.new-key`, `multiplayer.trust-new-key`).
  var newKeyWaiting: Bool?
  /// Etap 5: ile Maców sieci odpowiedziało jako modularOS przy ostatnim „+ Invite” (nil = jeszcze nie szukano).
  var nearby: Int?
  var deviceConnected: Bool?
  var driverInstalled: Bool?
  var inputMonitoring: Bool?
  var updateBackground: Bool?
  var previousAvailable: Bool?
  var reports: Bool?
  var installId: Bool?
  var sources: [SetupConsentID: Bool]?
  /// Stan listy przy wcięciu dla sesji wołającego (`session.*`).
  var list: AppOpsListSnapshot?
  /// Środowisko pracy (`mac.*` poza licznikami).
  var mac: AppOpsMacFacts?
  /// Żywe sesje według klienta (`mac.sessions.*`).
  var sessions: [AgentWorkplace.SessionClient: Int]?
  var tailscale: TailscaleState?
  /// Pole wyboru „Add context from my other agents” przy „+”.
  var addContext: Bool?
  /// Wynik ostatniego wyboru folderu z `show add-folder`.
  var addFolder: AgentAddFolderResult?
  /// Stan pliku „What your superagent knows” (bez treści).
  var superagentFile: AppOpsSuperagentFile?
  /// Etap 4: `/ask` dla Claude Code (`installed` / `partial` / `not installed`; nil = nie wiadomo).
  var askCommand: String?
}

/// Stan pliku „What your superagent knows” dla polecenia: rodzaj z `SuperagentFile.State`, rozmiar w KB (w górę) i dni
/// od ostatniej zmiany. Z samych metadanych i rodzaju; tekst pliku nigdy tu nie trafia.
struct AppOpsSuperagentFile: Equatable {
  var state: SuperagentFile.State
  var kb: Int
  var days: Int?

  init(_ st: SuperagentFile.Status, now: Date) {
    state = st.state
    kb = st.state == .missing ? 0 : (max(0, st.bytes) + 1023) / 1024
    days = st.state == .missing ? nil : st.modified.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) }
  }
}

/// Fakty o tym Macu dla strony `this-mac`: same tak / nie z zamkniętej listy i stan zgody na sterowanie Terminalem.
struct AppOpsMacFacts: Equatable {
  var claudeCode: Bool
  var codex: Bool
  var obsidian: Bool
  /// Wtyczka Obsidian połączona (nil = usługa jeszcze nie podała stanu).
  var obsidianPlugin: Bool?
  /// Zgoda macOS na sterowanie Terminalem (nil = nie wiadomo; wypełnia `AppOpsSettingsBackend.terminalControl`).
  var terminalControl: AgentTerminalControl? = nil
  var apps: [AgentWorkplace.App: Bool]

  /// Odczyt z dysku i z pamięci aplikacji: tylko sprawdzenie, czy plik istnieje, bez uruchamiania programów i bez
  /// pytania macOS o zgodę. Stan Automatyzacji czyta osobno sonda bez monitu (`terminalControl(_:)`).
  static func live() -> AppOpsMacFacts {
    let home = NSHomeDirectory()
    let exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    return AppOpsMacFacts(claudeCode: HubController.claudeOnDisk(home: home), codex: CodexPresence.codexDir,
                          obsidian: HubController.sources.obsidianFound(),
                          obsidianPlugin: StatusMenu.shared.agents?.pluginConnected, terminalControl: nil,
                          apps: AgentWorkplace.installedApps(home: home, exists: exists))
  }

  /// Stan zgody z sondy Automatyzacji. Tylko odpowiedź macOS wprost: „jeszcze nie pytano” to `not asked`, zgoda
  /// i odmowa to `allowed` / `not allowed`; reszta (np. Terminal nie działa, więc macOS nie odpowiada) = nil, bez
  /// zgadywania.
  static func terminalControl(_ s: PermissionStatus) -> AgentTerminalControl? {
    switch s {
    case .allowed: return .allowed
    case .denied, .restricted, .notAllowed: return .notAllowed
    case .notDetermined: return .notAsked
    default: return nil
    }
  }
}

/// Sesja wołającego na liście przy wcięciu (nil = nie odczytano).
struct AppOpsListSnapshot: Equatable {
  var pinned: Bool?
  var hidden: Bool?
  var place: WidgetSessionPlace?
}

/// Lista przy wcięciu jako wykonawca kluczy `session.*` i `list.*` (w aplikacji `WidgetController`, w testach atrapa).
/// Każda metoda dostaje sesję wołającego z ramki; żadna nie wybiera sesji sama.
protocol AppOpsListState: AnyObject {
  func listSnapshot(session sid: String) -> AppOpsListSnapshot
  /// Przypięcie tej sesji przekroczyłoby limit żywych przypiętych.
  func pinFull(session sid: String) -> Bool
  /// Przypięcie = Follow `agent:<sesja>`; `done(true)` = usługa przyjęła.
  func pinSession(_ sid: String, on: Bool, done: @escaping (Bool) -> Void)
  /// „Show” jednej ukrytej sesji (ukrywa tylko człowiek).
  func showSession(_ sid: String, done: @escaping (Bool) -> Void)
  /// „clear finished” bez filtra projektu.
  func clearFinished(done: @escaping (Bool) -> Void)
  /// „Show” wszystkich ukrytych gestem „Hide”.
  func showAllHidden(done: @escaping (Bool) -> Void)
}

enum AppOpsValues {
  static func onOff(_ b: Bool?) -> String? { b.map { $0 ? "on" : "off" } }
  static func word(_ b: Bool?, _ yes: String, _ no: String) -> String? { b.map { $0 ? yes : no } }

  /// `default` / `off` dla skrótu Glauki; inny skrót niż domyślny nie ma wartości na liście (brak odczytu).
  static func hotkey(_ cur: GlaukaHotkey??, _ def: GlaukaHotkey) -> String? {
    guard let cur else { return nil }
    guard let h = cur else { return "off" }
    return h == def ? "default" : nil
  }

  /// Wartość klucza w postaci z listy operacji; akcja i brak odczytu = nil.
  /// Klucz liczby par: lista (osoby albo własne Maki) i stan; nil = inny klucz.
  /// Etap 5: krok pierwszego startu (`multiplayer.setup`) z tych samych odczytów co strona; nil = brak odczytu.
  static func setupWord(tailscale: TailscaleState?, on: Bool?, status: MultiplayerStatus?, pairs: MultiplayerRead.Pairs?,
                        done: Bool) -> String? {
    var f = MultiplayerSetupFlow(done: done)
    if let t = tailscale { f.handle(.tailscale(t)) } else if !done { return nil }
    f.handle(.multiplayer(on: on == true, listening: status?.gate == "listening"))
    if let p = pairs, (p.macs.values.reduce(0, +) + p.people.values.reduce(0, +)) > 0 { f.handle(.paired) }
    return MultiplayerSetupFlow.word(f.step)
  }

  static func pairCount(_ k: AgentOpKey) -> (people: Bool, state: MultiplayerRead.PairState)? {
    let parts = k.rawValue.split(separator: ".")
    guard parts.count == 3, parts[0] == "multiplayer", parts[1] == "macs" || parts[1] == "people",
          let st = MultiplayerRead.PairState(rawValue: String(parts[2])) else { return nil }
    return (parts[1] == "people", st)
  }

  static func value(_ k: AgentOpKey, _ s: AppOpsSnapshot) -> String? {
    let w = s.widget
    let rec = s.remote?.vault.record
    switch k {
    case .notchWidget: return onOff(w?.widgetEnabled)
    case .notchDots: return s.dots?.rawValue
    case .notchLayout: return w?.sides.rawValue
    case .notchUnpinAll: return nil
    case .notchSound: return onOff(w?.soundsOn)
    case .notchInterruptAfter: return s.rules.map { String($0.minTurnMs / 1000) }
    case .notchBanners: return onOff(s.rules?.banners)
    case .notchWelcomeBack: return s.rules.map { String($0.awayAfterMs / 1000) }
    case .sessionPinned: return onOff(s.list?.pinned)
    case .sessionHidden: return onOff(s.list?.hidden)
    case .sessionPlace: return s.list?.place?.rawValue
    case .listClearFinished, .listShowHidden: return nil
    case .plusAddContext: return onOff(s.addContext)
    case .plusAddFolder: return s.addFolder?.rawValue
    case .agentsSuperagentFile: return s.superagentFile?.state.rawValue
    case .agentsSuperagentFileKb: return s.superagentFile.map { String($0.kb) }
    case .agentsSuperagentFileDays: return s.superagentFile?.days.map(String.init)
    case .agentsMayChange: return onOff(s.agentRow)
    case .agentsSetup: return word(s.installedByGesture, "installed", "not installed")
    case .agentsPastPrompts: return word(s.pastPromptsAllowed, "allowed", "not allowed")
    case .agentsHooks:
      switch s.hooks {
      case .current?: return "connected"
      case .outdated?: return "outdated"
      case .missing?, .skipped?: return "not installed"
      case .failed?, nil: return nil
      }
    case .agentsTerminalApp: return onOff(s.terminalAppSend)
    case .modelsConversationModel: return s.models?.conversation.model
    case .modelsConversationEffort: return s.models?.conversation.effort
    case .modelsReadingModel: return s.models?.reading.model
    case .modelsReadingEffort: return s.models?.reading.effort
    case .modelsCallsToday: return s.models?.calls.map { String($0.day) }
    case .macClaudeCode: return word(s.mac?.claudeCode, "installed", "not installed")
    case .macCodex: return word(s.mac?.codex, "installed", "not installed")
    case .macObsidian: return word(s.mac?.obsidian, "installed", "not installed")
    case .macObsidianPlugin: return word(s.mac?.obsidianPlugin, "connected", "not connected")
    case .macTerminalControl: return s.mac?.terminalControl?.rawValue
    case .macTerminal, .macIterm, .macWarp, .macGhostty, .macVscode, .macCursor, .macClaudeApp, .macCodexApp:
      guard let app = AgentWorkplace.App.allCases.first(where: { $0.key == k }) else { return nil }
      return s.mac.map { $0.apps[app] == true ? "installed" : "not installed" }
    case .macSessionsTerminal, .macSessionsObsidian, .macSessionsClaudeApp, .macSessionsCodexApp, .macSessionsOther:
      guard let c = AgentWorkplace.SessionClient.allCases.first(where: { $0.key == k }) else { return nil }
      return s.sessions.map { String(max(0, $0[c] ?? 0)) }
    case .pluginsCodex: return onOff(s.plugins[.codex])
    case .pluginsMultiplayer: return onOff(s.plugins[.multiplayer])
    case .pluginsPhone: return onOff(s.plugins[.phone])
    case .pluginsOtherMacs: return onOff(s.plugins[.otherMacs])
    case .pluginsVoice: return onOff(s.plugins[.voice])
    case .pluginsDictation: return onOff(s.plugins[.dictation])
    case .pluginsGallery: return onOff(s.plugins[.gallery])
    case .pluginsObsidian: return onOff(s.plugins[.obsidian])
    case .pluginsSecrets: return onOff(s.plugins[.secrets])
    case .pluginsGlauka: return onOff(s.plugins[.glauka])
    case .glaukaLookShortcut: return hotkey(w.map { $0.lookHotkey }, .default)
    case .glaukaShowShortcut: return hotkey(w.map { $0.toggleHotkey }, .toggleDefault)
    case .glaukaWriteShortcut: return hotkey(w.map { $0.writeHotkey }, .writeDefault)
    case .glaukaNeverSendImages: return onOff(s.neverSendImages)
    case .glaukaDrum: return onOff(w?.drumTab)
    case .glaukaHideFromSharing: return onOff(w?.hideGlaukaFromCapture)
    case .glaukaComments: return onOff(s.glaukaComments)
    case .voiceReadAloud: return onOff(w?.readAloud)
    case .voiceRemarks: return onOff(w?.readRemarks)
    case .voiceVoice:
      guard let w, let key = s.voiceKey else { return nil }
      return ReplyVoice.resolved(w.replyVoice, hasKey: key, cloudVoice: w.cloudVoice).rawValue
    case .voiceKey: return word(s.voiceKey, "set", "not set")
    case .voiceKeySuperagent: return onOff(s.voiceKeySuperagent)
    case .voiceKeepListening: return onOff(w?.keepListening)
    case .voiceJournal: return onOff(s.journal)
    case .voiceSpeechModel, .voiceTest: return nil
    case .remoteAccess: return s.remote.map { onOff($0.vault.enabled)! }
    case .remotePush: return s.remote.map { _ in onOff(rec?.push.enabled ?? false)! }
    case .remotePrivateNetworkOnly: return s.remote.map { _ in onOff(rec?.tailnetOnly ?? true)! }
    case .remotePassword: return s.remote.map { _ in rec?.account.password != nil ? "set" : "not set" }
    case .remoteAddress: return s.remote.map { _ in rec?.origin != nil ? "set" : "not set" }
    case .remoteUnlock: return nil
    case .remoteApproveDevice: return s.remote.map { $0.pending.isEmpty ? "none" : "waiting" }
    case .remoteReset:
      return s.remote.map { r in
        RemotePane.showsReset(RemotePaneInput(vault: r.vault, pending: r.pending, serviceSupportsRemote: r.serviceSupportsRemote, now: 0))
          ? "available" : "none"
      }
    case .remoteStatus: return s.remote.map { $0.vault.enabled && $0.status?.gate == "listening" ? "on" : "off" }
    case .multiplayerOn: return onOff(s.multiplayerOn)
    case .multiplayerInvite: return nil
    case .multiplayerInviteLink: return word(s.inviteMade, "set", "not set")
    case .multiplayerOwnControl: return onOff(s.multiplayer?.ownControl)
    case .multiplayerAcceptRequests: return onOff(s.multiplayer?.acceptRequests)
    case .multiplayerReach: return onOff(s.reach)
    case .multiplayerTailscale: return MultiplayerRead.tailscale(s.tailscale)
    case .multiplayerListening:
      return MultiplayerRead.listening(pluginOn: s.plugins[.multiplayer], onThisMac: s.multiplayerOn, status: s.multiplayer)
    case .multiplayerJoin: return nil
    case .multiplayerPair: return word(s.pairWaiting, "waiting", "none")
    case .multiplayerConfirm: return word(s.confirmWaiting, "waiting", "none")
    case .multiplayerMacsPaired, .multiplayerMacsWaitingForYou, .multiplayerMacsCompareCode, .multiplayerMacsWaitingForThem,
         .multiplayerMacsPaused, .multiplayerPeoplePaired, .multiplayerPeopleWaitingForYou, .multiplayerPeopleCompareCode,
         .multiplayerPeopleWaitingForThem, .multiplayerPeoplePaused:
      guard let p = s.pairs, let c = AppOpsValues.pairCount(k) else { return nil }
      return String(max(0, (c.people ? p.people : p.macs)[c.state] ?? 0))
    case .multiplayerReset: return "none"
    // Etap 5: liczba Maców sieci z ostatniego „+ Invite” (bez nazw i adresów), nowy klucz, flaga i krok pierwszego startu.
    case .multiplayerNearby: return s.nearby.map(String.init)
    case .multiplayerNewKey, .multiplayerTrustNewKey: return word(s.newKeyWaiting, "waiting", "none")
    case .multiplayerTailscaleIdentity: return onOff(MultiplayerFlags.identityOn(UserDefaults.standard))
    case .multiplayerSetup:
      return AppOpsValues.setupWord(tailscale: s.tailscale, on: s.multiplayerOn, status: s.multiplayer, pairs: s.pairs,
                                    done: MultiplayerFlags.setupDone(UserDefaults.standard))
    // Etap 2: agent, który odpowiada innym — same liczby ze statusu usługi (nigdy imiona ani ścieżki).
    case .multiplayerAgentProjects: return s.multiplayer?.agent.map { String($0.projects) }
    case .multiplayerPeopleAlwaysAllow: return s.multiplayer?.agent.map { String($0.alwaysAllow) }
    case .multiplayerAgentAnswersDay: return s.multiplayer?.agent.map { String($0.answersDay) }
    case .multiplayerAlwaysAllowRevokeAll, .multiplayerHoldAnswersAllOn: return nil
    // Etap 4: `/ask` — sam stan instalacji (bez ścieżek i treści plików).
    case .askCommand: return s.askCommand
    case .askInstall, .askUninstall: return nil
    case .generalOpenAtLogin: return onOff(s.loginItem)
    case .generalLanguage: return s.language
    case .ownerName: return s.ownerName
    case .generalKeyboardHints: return onOff(w?.keyHints)
    case .generalMode: return w?.appMode.rawValue
    case .generalRestart: return nil
    case .deviceConnected: return word(s.deviceConnected, "connected", "not connected")
    case .deviceDriver: return word(s.driverInstalled, "installed", "not installed")
    case .deviceInputMonitoring: return word(s.inputMonitoring, "allowed", "not allowed")
    case .deviceDisconnect: return nil
    case .superagentMode: return s.superagent?.mode.rawValue
    case .superagentChronicle: return onOff(s.superagent?.kronikaEnabled)
    case .superagentChronicleFolder: return s.superagent.map { $0.dir == nil ? "default" : "chosen" }
    case .updateCheck, .updateInstall: return nil
    case .updateBackground: return onOff(s.updateBackground)
    case .updatePrevious: return word(s.previousAvailable, "available", "none")
    case .reports: return onOff(s.reports)
    case .reportsInstallId: return word(s.installId, "set", "not set")
    case .reportsResetId: return nil
    case .aboutReport: return "none"
    case .sourcesFiles: return word(s.sources?[.files], "allowed", "not allowed")
    case .sourcesGmail: return onOff(s.sources?[.gmail])
    case .sourcesCalendar: return onOff(s.sources?[.calendar])
    case .sourcesWhatsapp: return onOff(s.sources?[.whatsapp])
    }
  }
}

// MARK: - wiązanie z aplikacją

/// Odczyt i zmiana przez `SettingsApply` i wiązania aplikacji (zdalny dostęp, Multiplayer, raporty, źródła danych,
/// aktualizacje). Wątek główny. W przebiegu testów nic nie idzie na port usługi ani do silnika instalacji.
final class AppOpsSettingsBackend: AppOpsBackend {
  static let shared = AppOpsSettingsBackend()

  /// Zapis ustawień (testy: własny egzemplarz z magazynem w katalogu tymczasowym i atrapą usługi).
  lazy var apply: SettingsApply = SettingsApply.shared
  var port: () -> Int = { AppConfig.paths.port }
  /// Odczyt `GET` z usługi zamiast `LocalHTTP` (testy: atrapa usługi o prawdziwym kształcie odpowiedzi); nil body =
  /// brak odpowiedzi 200. Ustawiony działa także w przebiegu testów.
  var getService: ((_ path: String, _ headers: [String: String], _ done: @escaping (Data?) -> Void) -> Void)?
  /// Kontroler Multiplayera i znacznik gestu (testy: kontroler na atrapie pęku kluczy).
  var multiplayer: () -> MultiplayerController = { MultiplayerWiring.shared.controller }
  var multiplayerGesture: () -> Void = { MultiplayerWiring.shared.gesture() }
  /// Aktualizacje z gita działają (aplikacja zbudowana ze źródeł). Aplikacja z .dmg sprawdza przez Sparkle („Check for
  /// Updates…” w menu), którego okna polecenie nie otwiera.
  var gitUpdates: () -> Bool = { GitUpdater.shared.enabled }
  /// Najdłużej czeka `multiplayer.on=on` na skutek gestu (`AgentMultiplayerConfirm`).
  var multiplayerLimit: TimeInterval = AgentMultiplayerConfirm.limit
  /// Najdłużej czeka odczyt z usługi (`app.read` ma 3 s).
  static let readMs = 2_000

  private lazy var mpClient = MultiplayerClient(transport: LocalMultiplayerTransport(port: { AppConfig.paths.port }))
  private lazy var engine: SetupEngineClient? = {
    guard !TestRun.isActive else { return nil }
    let pe = ProcessInfo.processInfo.environment
    let env = SetupEngineLocator.environment(from: pe, mode: ReadyAppWiring.mode)
    let dev = Bundle.main.bundleURL.pathExtension.lowercased() == "app" ? nil : pe["MO_SETUP_ENGINE"]
    guard case let .success(path) = SetupEngineLocator.locate(resourcesDirectory: Bundle.main.resourceURL, developerPath: dev)
    else { return nil }
    return SetupEngineClient(executable: path, environment: env, cwd: NSHomeDirectory(), runner: StreamingProcess(),
                             queue: DispatchQueue(label: "modularos.agent.consent"))
  }()

  // MARK: odczyt

  /// Lista przy wcięciu (klucze `session.*` i `list.*`).
  var list: () -> AppOpsListState? = { WidgetController.shared }
  /// Pole „+” (ustawienie `plus.add-context`).
  var plus: () -> PlusAgentDriver? = { WidgetController.shared.plus }
  /// Wynik ostatniego wyboru folderu (`plus.add-folder`).
  var addFolderResult: () -> AgentAddFolderResult = { AppShow.liveAddFolder.result }
  /// Fakty strony `this-mac`.
  var macFacts: () -> AppOpsMacFacts = AppOpsMacFacts.live
  /// Etap 4: `/ask` przez ten sam egzemplarz co People i wiersz w Settings › Multiplayer (`AskCommandInstall`): odczyt
  /// `ask-link status`, instalacja (skill, hook, pytania agentów) i zdjęcie. W przebiegu testów nigdy prawdziwe CLI
  /// (odczyt nil, zmiana nieudana); testy podmieniają.
  var askCommand: (@escaping (String?) -> Void) -> Void = { done in
    guard !TestRun.isActive else { return done(nil) }
    AskCommandInstall.shared.commandWord(done)
  }
  var askInstall: (@escaping (Bool) -> Void) -> Void = { done in
    guard !TestRun.isActive else { return done(false) }
    AskCommandInstall.shared.install(done: done)
  }
  var askUninstall: (@escaping (Bool) -> Void) -> Void = { done in
    guard !TestRun.isActive else { return done(false) }
    AskCommandInstall.shared.uninstall(force: true, done: done)
  }
  /// Stan pliku „What your superagent knows” w katalogu domowym (bez treści); podmiana w testach.
  var superagentFile: () -> AppOpsSuperagentFile = {
    AppOpsSuperagentFile(SuperagentFile.status(file: SuperagentFile.path(home: NSHomeDirectory())), now: Date())
  }
  /// Sonda zgody Automatyzacji dla Terminala (`mac.terminal-control`): `AEDeterminePermissionToAutomateTarget` z
  /// `askUserIfNeeded = false`, więc macOS nigdy nie pokazuje przy niej pytania. W przebiegu testów nigdy prawdziwa
  /// sonda (nil = nie wiadomo).
  var terminalProbe: (@escaping (PermissionStatus?) -> Void) -> Void = { done in
    guard !TestRun.isActive else { return done(nil) }
    Permissions.shared.automationStatus(.terminal) { done($0) }
  }
  /// Najdłużej czeka odczyt `mac.terminal-control` (sonda czeka na Terminal; bez odpowiedzi = nie wiadomo).
  static let terminalWaitMs = 1_500
  /// Lista agentów dla liczników sesji; nil = `GET /api/agents?monitor=1` usługi.
  var agentsSnapshot: ((@escaping (AgentsSnapshot?) -> Void) -> Void)?
  /// Pamięć stanu Tailscale: świeży wynik od razu, inaczej sprawdzenie w tle i najwyżej `tailscaleWaitMs` czekania.
  var tailscale = TailscaleStatusCache(probe: AppOpsSettingsBackend.probeTailscale)
  /// Najdłużej czeka odczyt `multiplayer.tailscale` (sprawdzenie trwa do 3 s, odczyt usługi ma 3 s na całość).
  static let tailscaleWaitMs = 1_500
  /// Stan i pary Multiplayera dla liczb par i `multiplayer.confirm`; nil = `GET status` i `GET peers` usługi.
  var multiplayerPairs: ((@escaping (MultiplayerStatus?, [MultiplayerPeer]?) -> Void) -> Void)?
  /// Zapamiętane zamiary par (Mac albo osoba), te same co na stronie Multiplayera.
  var multiplayerIntents: () -> [String: String] = {
    UserDefaults.standard.object(forKey: MultiplayerPeopleLook.intentKey) as? [String: String] ?? [:]
  }

  /// Klucz wymaga odczytu par (liczby, `multiplayer.pair`, `multiplayer.confirm`).
  static func readsPairs(_ k: AgentOpKey) -> Bool {
    k == .multiplayerPair || k == .multiplayerConfirm || k == .multiplayerNewKey || k == .multiplayerTrustNewKey
      || k == .multiplayerSetup || AppOpsValues.pairCount(k) != nil
  }

  /// Jedno sprawdzenie Tailscale (`status --json`); w przebiegu testów nigdy prawdziwy program.
  static func probeTailscale() -> TailscaleState? {
    guard !TestRun.isActive else { return nil }
    return TailscaleProbe(runner: ProcessTailscaleRunner(), pathEnv: RemoteWiring.shared.loginPath).state()
  }

  func read(_ keys: [AgentOpKey], done: @escaping ([AgentOpKey: String]) -> Void) { read(keys, session: nil, done: done) }

  func read(_ keys: [AgentOpKey], session: String?, done: @escaping ([AgentOpKey: String]) -> Void) {
    let rest = keys.filter { !$0.isListState }
    let mine = keys.contains(where: \.actsOnCallerSession) ? session.flatMap { sid in list()?.listSnapshot(session: sid) } : nil
    let finish = { (s0: AppOpsSnapshot) in
      var s = s0
      s.list = mine
      var out: [AgentOpKey: String] = [:]
      for k in keys { if let v = AppOpsValues.value(k, s) { out[k] = v } }
      done(out)
    }
    // Sam stan listy: bez migawki ustawień.
    if rest.isEmpty { return finish(AppOpsSnapshot()) }
    snapshot(rest, done: finish)
  }

  func refusal(_ c: AppOpsChange) -> AppOpsReason? {
    guard c.key == .sessionPinned, c.value == "on", let sid = c.session, let l = list() else { return nil }
    return l.listSnapshot(session: sid).pinned != true && l.pinFull(session: sid) ? .pinLimit : nil
  }

  /// Migawka tylko z tych źródeł, których klucze są potrzebne; źródła sieciowe równolegle, z limitem czasu.
  func snapshot(_ keys: [AgentOpKey], done: @escaping (AppOpsSnapshot) -> Void) {
    var s = AppOpsSnapshot()
    let need = Set(keys.map { $0.rawValue.split(separator: ".").first.map(String.init) ?? $0.rawValue })
    func wants(_ ks: AgentOpKey...) -> Bool { ks.contains { keys.contains($0) } }
    // Lokalnie, od razu.
    s.widget = apply.store.value
    for id in PluginID.allCases { s.plugins[id] = apply.plugins.isOn(id) }
    s.neverSendImages = GlaukaDeskPrefs.shared.neverSendImages
    let sw = AgentSwitch.standard
    s.agentRow = sw.row
    s.installedByGesture = sw.installedByGesture
    s.hooks = HooksMonitor.shared.snapshot.verdict?.state
    if need.contains("voice") {
      let k = AppKeys.shared.elevenlabs
      s.voiceKey = k.present
      s.voiceKeySuperagent = k.superagent
    }
    if need.contains("remote") { s.remote = RemoteWiring.shared.snapshot }
    if need.contains("multiplayer") {
      s.multiplayerOn = multiplayer().status.enabledOnThisMac
      if wants(.multiplayerInviteLink, .multiplayerReach) {
        let box = inviteBox()
        if case .made = box.invite.stage { s.inviteMade = true } else { s.inviteMade = false }
        s.reach = box.entrance.health == .reachable
      }
      // Pary czyta tylko Multiplayer włączony tu i w dodatku (jak strona); inaczej nic nie czeka, a liczb nie ma.
      if keys.contains(where: Self.readsPairs), !(s.plugins[.multiplayer] == true && s.multiplayerOn == true) {
        s.confirmWaiting = false
        s.pairWaiting = false
      }
    }
    if need.contains("general") { s.loginItem = Permissions.shared.status(.loginItem) == .allowed }
    if need.contains("mac") { s.mac = macFacts() }
    if wants(.plusAddContext) { s.addContext = plus()?.loadAssist() }
    if wants(.plusAddFolder) { s.addFolder = addFolderResult() }
    if wants(.agentsSuperagentFile, .agentsSuperagentFileKb, .agentsSuperagentFileDays) { s.superagentFile = superagentFile() }
    if need.contains("device") {
      s.deviceConnected = ModuleDevice.usbPresence == .present
      s.inputMonitoring = Permissions.shared.status(.inputMonitoring) == .allowed
    }
    if need.contains("update") { s.updateBackground = GitUpdater.shared.prepareInBackground }
    if keys.contains(.reports) || keys.contains(.reportsInstallId) {
      if let c = TelemetryWiring.shared.client {
        let i = c.aboutInput()
        if case let .record(r) = i.vault { s.reports = r.enabled && !i.lockFile && !i.fileOff && i.envVar == nil } else { s.reports = false }
        s.installId = c.lastStatus?.installId != nil
      }
    }
    // Sieć i procesy: równolegle, każde z limitem czasu.
    let g = DispatchGroup()
    let local = TestRun.isActive
    func get(_ path: String, headers: [String: String] = [:], _ f: @escaping (Data) -> Void) {
      if let fetch = getService {
        g.enter()
        return fetch(path, headers) { body in
          let deliver = {
            if let body { f(body) }
            g.leave()
          }
          if Thread.isMainThread { deliver() } else { DispatchQueue.main.async(execute: deliver) }
        }
      }
      guard !local else { return }
      g.enter()
      LocalHTTP.shared.get(port: port(), path: path, headers: headers, timeoutMs: Self.readMs) { r in
        DispatchQueue.main.async {
          if case let .response(200, body) = r { f(body) }
          g.leave()
        }
      }
    }
    if wants(.notchDots, .notchInterruptAfter, .notchBanners, .notchWelcomeBack, .glaukaComments, .voiceJournal, .agentsTerminalApp) {
      // Pola tablicy stoją pod `settings` (kształt pilnuje wzorzec usługi, `DockSettingsRead`).
      get("/api/settings") { body in
        let r = DockSettingsRead.parse(body)
        s.dots = r.dots
        s.rules = r.rules
        s.glaukaComments = r.glaukaComments
        s.journal = r.journal
        s.terminalAppSend = r.terminalAppSend
      }
    }
    if wants(.generalLanguage, .ownerName) {
      get("/api/config", headers: ["X-MC-Dock": "1"]) { body in
        if let cfg = try? DaemonConfigView.decode(body) {
          s.language = cfg.language
          s.ownerName = cfg.ownerName ?? ""
        }
      }
    }
    if need.contains("superagent") { get(SuperagentRoute.settings.rawValue) { s.superagent = SuperagentSettings.decode($0) } }
    if need.contains("models"), !local {
      g.enter()
      apply.postToService("/api/glauka/models", Data(#"{"op":"get"}"#.utf8)) { status, data in
        if status == 200 { s.models = ModelsSnapshot.decode(data) }
        g.leave()
      }
    }
    // Zgoda na sterowanie Terminalem: sonda bez monitu, najwyżej `terminalWaitMs`; spóźniona odpowiedź się nie liczy.
    if wants(.macTerminalControl) {
      g.enter()
      var once = false
      let finish: (PermissionStatus?) -> Void = { st in
        guard !once else { return }
        once = true
        if let v = st.flatMap(AppOpsMacFacts.terminalControl) { s.mac?.terminalControl = v }
        g.leave()
      }
      terminalProbe { st in
        if Thread.isMainThread { finish(st) } else { DispatchQueue.main.async { finish(st) } }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.terminalWaitMs)) { finish(nil) }
    }
    // Stan Tailscale z pamięci (w testach sprawdzenie nie uruchamia programu: `probeTailscale`).
    if wants(.multiplayerTailscale, .multiplayerSetup) {
      g.enter()
      tailscale.read(waitMs: Self.tailscaleWaitMs) { st in
        s.tailscale = st
        g.leave()
      }
    }
    if wants(.askCommand) {
      g.enter()
      askCommand { w in
        let deliver = { s.askCommand = w; g.leave() }
        if Thread.isMainThread { deliver() } else { DispatchQueue.main.async(execute: deliver) }
      }
    }
    if keys.contains(where: { $0.rawValue.hasPrefix("mac.sessions.") }) {
      if let read = agentsSnapshot {
        g.enter()
        read { snap in
          s.sessions = snap.map(AgentWorkplace.sessionCounts)
          g.leave()
        }
      } else {
        get(AgentsSnapshot.path) { body in
          if let snap = try? AgentsSnapshot.decode(body) { s.sessions = AgentWorkplace.sessionCounts(snap) }
        }
      }
    }
    // Nasłuch pyta usługę tylko przy włączonym dodatku i Multiplayerze na tym Macu (inaczej wartość `off` bez pytania).
    let listening = wants(.multiplayerListening, .multiplayerSetup) && s.plugins[.multiplayer] == true && s.multiplayerOn == true
    if wants(.multiplayerOwnControl, .multiplayerAcceptRequests, .multiplayerAgentProjects, .multiplayerPeopleAlwaysAllow,
             .multiplayerAgentAnswersDay) || listening, !local {
      g.enter()
      mpClient.status { r in
        DispatchQueue.main.async {
          if case let .success(st) = r { s.multiplayer = st }
          g.leave()
        }
      }
    }
    if keys.contains(.multiplayerNearby) {
      // Lokalnie jak `apply.store` wyżej: stan pudełka „+ Invite” w pamięci aplikacji, bez sieci.
      let b = MultiplayerNearbyBox.shared
      s.nearby = b.looked ? b.rows.filter { $0.state == .ready }.count : nil
    }
    if keys.contains(where: Self.readsPairs), s.plugins[.multiplayer] == true, s.multiplayerOn == true {
      let intents = multiplayerIntents()
      let take = { (st: MultiplayerStatus?, peers: [MultiplayerPeer]?) in
        let r = MultiplayerRead.reading(peers, status: st, intents: intents)
        s.pairs = r.pairs
        s.confirmWaiting = r.confirmWaiting
        s.pairWaiting = r.pairWaiting
        s.newKeyWaiting = peers.map { $0.contains { $0.state == "key-changed" } }
      }
      if let read = multiplayerPairs {
        g.enter()
        read { st, peers in
          let deliver = { take(st, peers); g.leave() }
          if Thread.isMainThread { deliver() } else { DispatchQueue.main.async(execute: deliver) }
        }
      } else if !local {
        g.enter()
        mpClient.status { r in
          let st = try? r.get()
          self.mpClient.peers { pr in
            let peers = try? pr.get()
            DispatchQueue.main.async {
              take(st, peers)
              g.leave()
            }
          }
        }
      }
    }
    if wants(.agentsPastPrompts), !local {
      g.enter()
      OnboardingClient(poster: LocalDaemonPoster(port: port())).status { r in
        let consented = (try? r.get().learn)?.consented
        DispatchQueue.main.async {
          s.pastPromptsAllowed = consented
          g.leave()
        }
      }
    }
    if wants(.updatePrevious), !local {
      g.enter()
      GitUpdater.shared.restoreCandidate { c in
        s.previousAvailable = c != nil
        g.leave()
      }
    }
    if need.contains("sources"), let e = engine {
      g.enter()
      _ = e.start(.consentList, onEvent: { _ in }, completion: { _, t in
        let list = SetupConsentBook(catalog: [], list: SetupConsentBook.events(t))
        DispatchQueue.main.async {
          var m: [SetupConsentID: Bool] = [:]
          for id in [SetupConsentID.files, .gmail, .calendar, .whatsapp] { m[id] = list.isOn(id) }
          s.sources = m
          g.leave()
        }
      })
    }
    var finished = false
    let end = {
      guard !finished else { return }
      finished = true
      done(s)
    }
    g.notify(queue: .main, execute: end)
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.readMs + 500), execute: end)
  }

  // MARK: zmiana

  /// Warunki wstępne tych samych gałęzi co w `apply` (tam sprawdzane drugi raz, już po kliknięciu).
  func ready(_ c: AppOpsChange) -> Bool {
    switch c.key {
    case .generalRestart: return AppModeWiring.shared.restartNeeded
    case .updateInstall:
      if case .ready = GitUpdater.shared.backgroundState { return true }
      return false
    case .remoteAccess, .remotePush, .remotePrivateNetworkOnly, .remoteUnlock: return apply.plugins.isOn(.phone)
    case .multiplayerOn, .multiplayerInvite, .multiplayerJoin, .multiplayerOwnControl, .multiplayerAcceptRequests, .multiplayerReach,
         .multiplayerAlwaysAllowRevokeAll, .multiplayerHoldAnswersAllOn, .askInstall:
      return apply.plugins.isOn(.multiplayer)
    default: return true
    }
  }

  /// Dodatek, bez którego zmiana nie ma drogi (nil = żaden).
  static func plugin(of k: AgentOpKey) -> PluginID? {
    switch k {
    case .remoteAccess, .remotePush, .remotePrivateNetworkOnly, .remoteUnlock: return .phone
    case .multiplayerOn, .multiplayerInvite, .multiplayerJoin, .multiplayerOwnControl, .multiplayerAcceptRequests, .multiplayerReach,
         .multiplayerAlwaysAllowRevokeAll, .multiplayerHoldAnswersAllOn, .askInstall:
      return .multiplayer
    default: return nil
    }
  }

  /// Zmiana idzie przez usługę (porażka = usługa nie przyjęła albo nie odpowiedziała).
  static func viaService(_ k: AgentOpKey) -> Bool {
    switch k {
    case .notchDots, .notchInterruptAfter, .notchBanners, .notchWelcomeBack, .notchUnpinAll, .agentsTerminalApp,
         .modelsConversationModel, .modelsConversationEffort, .modelsReadingModel, .modelsReadingEffort, .glaukaComments,
         .voiceJournal, .generalLanguage, .ownerName, .superagentChronicle, .multiplayerOwnControl,
         .multiplayerAcceptRequests, .sessionPinned:
      return true
    default: return false
    }
  }

  func notReadyCause(_ c: AppOpsChange) -> AppOpsCause {
    if let p = Self.plugin(of: c.key), !apply.plugins.isOn(p) { return .pluginOff }
    return .notAvailable
  }

  func change(_ c: AppOpsChange, done: @escaping (AppOpsCause?) -> Void) {
    // Aplikacja z .dmg: sprawdzenie z gita nie istnieje, więc prawdziwa przyczyna zamiast „didn't work”.
    if c.key == .updateCheck, !gitUpdates() { return done(.notAvailable) }
    if let p = Self.plugin(of: c.key), !apply.plugins.isOn(p) { return done(.pluginOff) }
    if c.key == .multiplayerOn, c.value == "on" { return multiplayerOn(done) }
    if c.key == .multiplayerInvite { return invite(done) }
    // Dołączenie idzie wyłącznie przez `join(call:…)` z linkiem jednego wywołania; bez niego nie ma czym dołączyć.
    if c.key == .multiplayerJoin { return done(.noLink) }
    apply(c) { ok in done(ok ? nil : Self.viaService(c.key) ? .serviceRefused : .applyError) }
  }

  /// `multiplayer.on=on`: gest jak „Turn on” w panelu i czekanie na jego skutek (`AgentMultiplayerConfirm`).
  private func multiplayerOn(_ done: @escaping (AppOpsCause?) -> Void) {
    multiplayerGesture()
    AgentMultiplayerConfirm.enable(multiplayer(), limit: multiplayerLimit, done: done)
  }

  func apply(_ c: AppOpsChange, done: @escaping (Bool) -> Void) {
    let v = c.value
    let on = v == "on"
    let a = apply
    switch c.key {
    case .notchWidget: a.setWidget(on); done(true)
    case .notchDots:
      guard let d = WidgetDotsSetting(rawValue: v) else { return done(false) }
      a.setDots(d) { done($0.ok) }
    case .notchLayout:
      guard let x = WidgetSides(rawValue: v) else { return done(false) }
      a.setSides(x); done(true)
    case .notchUnpinAll: a.clearFocus(done: done)
    case .notchSound: a.setSounds(on); done(true)
    case .notchInterruptAfter:
      guard let n = Int(v) else { return done(false) }
      a.setMinTurn(n * 1000) { r, _ in done(r != nil) }
    case .notchBanners: a.setBanners(on) { r, _ in done(r != nil) }
    case .notchWelcomeBack:
      guard let n = Int(v) else { return done(false) }
      a.setAway(n * 1000) { r, _ in done(r != nil) }
    case .sessionPinned, .sessionHidden, .listClearFinished, .listShowHidden: listChange(c, done)
    case .plusAddContext:
      guard let p = plus() else { return done(false) }
      p.setAddContext(on)
      done(true)
    case .agentsMayChange: AgentSwitch.standard.row = on; done(true)
    case .agentsTerminalApp: terminalApp(on, done)
    case .modelsConversationModel: models(ModelsPatch(group: "conversation", model: v), done)
    case .modelsConversationEffort: models(ModelsPatch(group: "conversation", effort: v), done)
    case .modelsReadingModel: models(ModelsPatch(group: "reading", model: v), done)
    case .modelsReadingEffort: models(ModelsPatch(group: "reading", effort: v), done)
    case .pluginsCodex: plugin(.codex, on, done)
    case .pluginsMultiplayer: plugin(.multiplayer, on, done)
    case .pluginsOtherMacs: plugin(.otherMacs, on, done)
    case .pluginsPhone: plugin(.phone, on, done)
    case .pluginsVoice: plugin(.voice, on, done)
    case .pluginsDictation: plugin(.dictation, on, done)
    case .pluginsGallery: plugin(.gallery, on, done)
    case .pluginsObsidian: plugin(.obsidian, on, done)
    case .pluginsSecrets: plugin(.secrets, on, done)
    case .pluginsGlauka: plugin(.glauka, on, done)
    case .glaukaLookShortcut: a.setLookHotkey(v == "off" ? nil : .default); done(true)
    case .glaukaShowShortcut: a.setToggleHotkey(v == "off" ? nil : .toggleDefault); done(true)
    case .glaukaWriteShortcut: a.setWriteHotkey(v == "off" ? nil : .writeDefault); done(true)
    case .glaukaNeverSendImages: a.setNeverSendImages(on); done(true)
    case .glaukaDrum: a.setDrumTab(on); done(true)
    case .glaukaHideFromSharing: a.setHideFromCapture(on); done(true)
    case .glaukaComments: a.setGlauka(on) { done($0 == on) }
    case .voiceReadAloud: a.setReadAloud(on); done(true)
    case .voiceRemarks: a.setReadRemarks(on); done(true)
    case .voiceVoice:
      guard let rv = ReplyVoice(rawValue: v) else { return done(false) }
      a.setReplyVoice(rv); done(true)
    case .voiceKeySuperagent:
      guard AppKeys.shared.elevenlabs.present else { return done(false) }
      AppKeys.shared.setSuperagent(on); done(true)
    case .voiceKeepListening: a.setKeepListening(on); done(true)
    case .voiceJournal: a.setJournal(on) { done($0 == on) }
    case .voiceSpeechModel:
      // Wynik od razu po starcie pobierania; model już na tym Macu też jest stanem, o który proszono.
      if a.downloadSpeechModel() { return done(true) }
      done(a.speechModel().asset == .installed)
    case .voiceTest: WidgetVoice.shared.testVoice(); done(true)
    case .remoteAccess:
      guard a.plugins.isOn(.phone) else { return done(false) }
      // Ta sama droga co „Turn on” w panelu: odczyt pęku, potem zapis. Hasła nie ustawia.
      RemoteWiring.shared.setEnabled(on) { done(RemoteWiring.shared.snapshot.vault.enabled == on) }
    case .remotePush:
      guard a.plugins.isOn(.phone) else { return done(false) }
      done(RemoteWiring.shared.controller.setPush(on) == nil)
    case .remotePrivateNetworkOnly:
      guard a.plugins.isOn(.phone) else { return done(false) }
      done(RemoteWiring.shared.controller.setTailnetOnly(on) == nil)
    case .remoteUnlock:
      guard a.plugins.isOn(.phone) else { return done(false) }
      done(RemoteWiring.shared.controller.unlock() == nil)
    case .multiplayerOn:
      guard a.plugins.isOn(.multiplayer) else { return done(false) }
      if on {
        multiplayerOn { cause in
          if cause == nil { self.entrance().switched(true) }
          done(cause == nil)
        }
      } else {
        let ok = multiplayer().disableFromPanel() == nil
        // Ten sam gest co przełącznik strony: wejście otwarte stąd schodzi razem z Multiplayerem.
        if ok { entrance().switched(false) }
        done(ok)
      }
    case .multiplayerInvite: invite { done($0 == nil) }
    case .multiplayerJoin: done(false)
    case .multiplayerTailscaleIdentity:
      // Tylko flaga aplikacji; każde „Trust new key” i „Pair” dalej wymaga kliknięcia człowieka, a usługa sprawdza
      // login i klucz sama. Włączenie po kliknięciu karty (klasa z listy).
      MultiplayerFlags.setIdentity(on, UserDefaults.standard)
      MultiplayerSettingsClassic.tailscaleIdentity = on
      done(true)
    case .multiplayerOwnControl:
      guard a.plugins.isOn(.multiplayer), !TestRun.isActive else { return done(false) }
      mpClient.setOwnControl(on) { r in DispatchQueue.main.async { if case .ok = r { done(true) } else { done(false) } } }
    case .multiplayerAcceptRequests:
      guard a.plugins.isOn(.multiplayer), !TestRun.isActive else { return done(false) }
      mpClient.setAcceptRequests(on) { r in DispatchQueue.main.async { if case .ok = r { done(true) } else { done(false) } } }
    case .multiplayerReach:
      guard a.plugins.isOn(.multiplayer) else { return done(false) }
      reach(on, done)
    // Etap 2: obniżenia dla wszystkich osób naraz (każda zmiana po jednej osobie, wynik dopiero po wszystkich).
    case .multiplayerAlwaysAllowRevokeAll, .multiplayerHoldAnswersAllOn:
      guard a.plugins.isOn(.multiplayer), !TestRun.isActive else { return done(false) }
      let revoke = c.key == .multiplayerAlwaysAllowRevokeAll
      mpClient.peers { [mpClient] r in
        guard case let .success(peers) = r else { return DispatchQueue.main.async { done(false) } }
        let people = peers.filter { $0.role != "own" && (revoke ? $0.alwaysAllow == true : $0.holdAnswers != true) }
        let g = DispatchGroup()
        var ok = true
        let lock = NSLock()
        for p in people {
          g.enter()
          let end: (MultiplayerCallResult) -> Void = { r in
            if case .ok = r {} else { lock.lock(); ok = false; lock.unlock() }
            g.leave()
          }
          if revoke { mpClient.setAlwaysAllow(peerId: p.peerId, on: false, end) } else { mpClient.setHoldAnswers(peerId: p.peerId, on: true, end) }
        }
        g.notify(queue: .main) { done(ok) }
      }
    // Etap 4: „Install /ask” po kliknięciu karty (klasa z listy; pytania agentów włącza ta sama droga co People)
    // i zdjęcie bez karty (obniżenie). Wynik dopiero po skillu, hooku i przełączniku usługi.
    case .askInstall: askInstall(done)
    case .askUninstall: askUninstall(done)
    case .generalOpenAtLogin: done(a.setLoginItem(on) == on)
    case .generalLanguage: if !a.setLanguage(v, done: done) { done(false) }
    case .ownerName: if !a.setOwnerName(v, done: { r in if case .saved = r { done(true) } else { done(false) } }) { done(false) }
    case .generalKeyboardHints: a.setKeyHints(on); done(true)
    case .generalMode:
      guard let m = AppMode(rawValue: v) else { return done(false) }
      a.setMode(m); done(true)
    case .generalRestart:
      // Tylko po kliknięciu karty (klasa z listy); restart pyta jeszcze o pracę w toku.
      guard AppModeWiring.shared.restartNeeded else { return done(false) }
      done(true)
      let intent = WindowRegistry.shared.intent()
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { WindowRegistry.shared.raising(intent) { a.restartForMode() } }
    case .deviceDisconnect:
      // Odłączenie modułu robi integrator okna (domknięcie `onDisconnectModule`); bez okna nie ma tej drogi.
      done(false)
    case .superagentChronicle: a.setChronicle(on) { done($0.ok) }
    case .updateCheck:
      // Sprawdzenie bez okna z wynikiem (`manual: false`): wynik czyta `modularos get`.
      GitUpdater.shared.checkNow(manual: false); done(GitUpdater.shared.enabled)
    case .updateInstall:
      // Gotowa wersja: własne okno pytania o restart aplikacji; restart dopiero po kliknięciu w tym oknie.
      guard case .ready = GitUpdater.shared.backgroundState else { return done(false) }
      GitUpdater.shared.showRestartPrompt()
      done(true)
    case .updateBackground: a.setUpdateInBackground(on); done(true)
    case .reports: a.setReports(on); done(true)
    case .reportsResetId:
      guard TelemetryWiring.shared.client != nil else { return done(false) }
      a.resetInstallId(done: done)
    case .sourcesGmail: consent(.gmail, on, done)
    case .sourcesCalendar: consent(.calendar, on, done)
    case .sourcesWhatsapp: consent(.whatsapp, on, done)
    // Odczyt bez zmiany (status, sekret, tylko człowiek): wykonawca odrzuca je wcześniej.
    case .agentsSetup, .agentsPastPrompts, .agentsHooks, .modelsCallsToday, .voiceKey,
         .remotePassword, .remoteAddress, .remoteApproveDevice, .remoteReset, .remoteStatus, .multiplayerInviteLink,
         .multiplayerPair, .multiplayerConfirm, .multiplayerReset, .deviceConnected, .deviceDriver,
         .deviceInputMonitoring, .superagentMode, .superagentChronicleFolder, .updatePrevious, .reportsInstallId,
         .aboutReport, .sourcesFiles, .sessionPlace, .plusAddFolder, .macClaudeCode, .macCodex, .macObsidian,
         .macObsidianPlugin, .macTerminalControl, .macTerminal, .macIterm, .macWarp, .macGhostty, .macVscode, .macCursor,
         .macClaudeApp, .macCodexApp, .macSessionsTerminal, .macSessionsObsidian, .macSessionsClaudeApp,
         .macSessionsCodexApp, .macSessionsOther, .multiplayerTailscale, .multiplayerListening, .agentsSuperagentFile,
         .agentsSuperagentFileKb, .agentsSuperagentFileDays, .multiplayerMacsPaired, .multiplayerMacsWaitingForYou,
         .multiplayerMacsCompareCode, .multiplayerMacsWaitingForThem, .multiplayerMacsPaused, .multiplayerPeoplePaired,
         .multiplayerPeopleWaitingForYou, .multiplayerPeopleCompareCode, .multiplayerPeopleWaitingForThem,
         .multiplayerPeoplePaused, .multiplayerNearby, .multiplayerNewKey, .multiplayerTrustNewKey, .multiplayerSetup,
         .multiplayerAgentProjects, .multiplayerPeopleAlwaysAllow, .multiplayerAgentAnswersDay, .askCommand:
      done(false)
    }
  }

  /// Zmiana stanu listy: klucz sesji zawsze na sesji z ramki (`c.session`), bez niej nic się nie dzieje.
  private func listChange(_ c: AppOpsChange, _ done: @escaping (Bool) -> Void) {
    guard let l = list() else { return done(false) }
    if c.key.actsOnCallerSession, c.session == nil { return done(false) }
    switch c.key {
    case .sessionPinned: l.pinSession(c.session!, on: c.value == "on", done: done)
    // Ukrywa tylko człowiek: `on` nie ma tu drogi także wtedy, gdyby ominęło sprawdzenie wartości.
    case .sessionHidden: c.value == "off" ? l.showSession(c.session!, done: done) : done(false)
    case .listClearFinished: l.clearFinished(done: done)
    case .listShowHidden: l.showAllHidden(done: done)
    default: done(false)
    }
  }

  private func plugin(_ id: PluginID, _ on: Bool, _ done: @escaping (Bool) -> Void) {
    guard apply.plugins.info(id).available else { return done(false) }
    apply.setPlugin(id, on)
    done(apply.plugins.isOn(id) == on)
  }

  /// Kanał „wpisz do terminala” do kart Terminal.app: ta sama droga zapisu co wiersz okna
  /// (`SettingsApply.setTerminalAppSend`); wynik z odpowiedzi usługi (brak pola rozstrzyga odczyt po zmianie).
  private func terminalApp(_ on: Bool, _ done: @escaping (Bool) -> Void) {
    apply.setTerminalAppSend(on) { v in done(v == on) }
  }

  private func models(_ p: ModelsPatch, _ done: @escaping (Bool) -> Void) {
    apply.setModels(p) { _, ok in done(ok) }
  }

  /// „Allow” na karcie `do multiplayer.invite`: strona Multiplayera w Settings (link widać tam jak dziś), szturchnięcie
  /// strażnika wejścia i link, który od razu trafia do schowka (jak „Create invite link” i „Copy link”; przy wyłączonym
  /// Multiplayerze ten sam gest go włącza). Wynik, gdy link jest w schowku, najwyżej po
  /// `inviteLimit`. Link nie trafia do wyniku ramki, dziennika ani linii śladu.
  func invite(_ done: @escaping (AppOpsCause?) -> Void) {
    guard apply.plugins.isOn(.multiplayer), let page = multiplayerPage() else { return done(.notAvailable) }
    let m = page.model
    let box = inviteBox()
    let actions = page.actions
    box.entrance.kick()
    let r = MultiplayerClassicView.readiness(m)
    box.invite.createAndCopy(on: r.on, listening: r.listening) { MultiplayerClassicView.turnOn(box, actions) }
    Self.wait(limit: Self.inviteLimit, done: done) {
      switch box.invite.stage {
      case .made: return box.invite.copied ? .some(nil) : nil
      case let .failed(why):
        return .some(why == MultiplayerInviteModel.Copy.noTailscale || why == MultiplayerInviteModel.Copy.notOn
                     || why == MultiplayerInviteModel.Copy.noService ? .notReady : .applyError)
      case .none, .making: return nil
      }
    }
  }

  /// Najdłużej czeka „Allow” zapraszającego na link w schowku (Multiplayer może się dopiero włączać).
  static let inviteLimit: TimeInterval = 30
  /// Najdłużej czeka „Connect” na wynik dołączenia (usługa czeka na drugi Mac do 15 s).
  static let joinLimit: TimeInterval = 22

  /// Strona Multiplayera, na której działa link: okno Settings na tej stronie, model strony i jej akcje (testy: atrapa
  /// strony na prawdziwym panelu). nil = strony nie ma; w przebiegu testów bez atrapy nigdy okno.
  var multiplayerPage: () -> (model: MultiplayerPaneModel, actions: MultiplayerSettingsActions)? = {
    guard !TestRun.isActive else { return nil }
    let w = SettingsWindow.show(section: .multiplayer)
    return w.controller.state.multiplayer.map { ($0, w.controller.actions.multiplayer) }
  }
  /// Link i strażnik wejścia strony (testy: pudełko na atrapie usługi, schowka i Tailscale).
  var inviteBox: () -> MultiplayerInviteBox = { MultiplayerInviteBox.shared }
  /// Strażnik wejścia (ten sam, który rysuje linię zdrowia strony).
  var entrance: () -> MultiplayerServeGuard = { MultiplayerInviteBox.shared.entrance }

  /// Linki ze schowka po „Paste link”, każdy pod kluczem swojego wywołania (do `join(call:…)`); żyją tylko między
  /// kartami tego wywołania. Odmowa albo termin jednego wywołania nie dotyka linku drugiego.
  private var pendingJoins: [String: String] = [:]
  /// Dołączenia czekające na pole strony: jedno pole linku na stronie, więc „Connect” kolejnego wywołania rusza dopiero
  /// po wyniku poprzedniego (inaczej wklejenie drugiego linku zdjęłoby pierwszy w trakcie).
  private var joinQueue: [() -> Void] = []
  private var joinBusy = false

  /// Liczba linków w pamięci (testy: odmowa i termin czyszczą wyłącznie swój).
  var pendingJoinCount: Int { pendingJoins.count }
  /// Odczyt schowka po kliknięciu „Paste link”; w przebiegu testów nigdy prawdziwy schowek.
  var readClipboard: () -> String? = { TestRun.isActive ? nil : NSPasteboard.general.string(forType: .string) }
  /// Wejście tego Maca osiągalne według ostatniego odczytu strażnika (karta mówi, co „Connect” włączy).
  var reachOn: () -> Bool = { MultiplayerInviteBox.shared.entrance.health == .reachable }

  func pasteJoin(call: String) -> AppOpsJoinPaste {
    pendingJoins[call] = nil
    switch MultiplayerInviteModel.pasted(readClipboard()) {
    case let .noLink(why): return .noLink(why)
    case let .link(l, text):
      pendingJoins[call] = text
      let ready = multiplayer().status.enabledOnThisMac && reachOn()
      return .connect(name: l.displayName, host: l.host, turnsOn: !ready)
    }
  }

  func forgetJoin(call: String) { pendingJoins[call] = nil }

  /// „Connect” na karcie wywołania `call`: link tego wywołania w polu strony Multiplayera i ta sama droga co jej
  /// „Connect” (przy wyłączonym Multiplayerze gest włączenia; zawsze szturchnięcie strażnika wejścia).
  /// Link musi dawać nazwę i Maca z karty. Wynik z klasy dołączenia (`MultiplayerInviteModel.joinOutcome`), najwyżej po
  /// `joinLimit`; kolejne dołączenie czeka na wynik poprzedniego.
  func join(call: String, name: String, host: String, done: @escaping (AppOpsCause?) -> Void) {
    join(call: call, name: name, host: host, alive: { true }, done: done)
  }

  /// Dołączenie, które czekało w kolejce na wynik poprzedniego, przed `joinNow` sprawdza `alive`: po terminie albo
  /// anulowaniu wywołania kończy się wynikiem terminu i nic nie łączy (link nie trafia do pola strony).
  func join(call: String, name: String, host: String, alive: @escaping () -> Bool, done: @escaping (AppOpsCause?) -> Void) {
    let text = pendingJoins.removeValue(forKey: call)
    guard let text, case let .link(l, _) = MultiplayerInviteModel.pasted(text), l.displayName == name, l.host == host
    else { return done(.noLink) }
    // Dołączenie z kolejki rusza po wyniku poprzedniego: okno strony z zamiarem z chwili kliknięcia karty.
    let intent = WindowRegistry.shared.intent()
    let run = { [weak self] in
      guard let self else { return done(.applyError) }
      guard alive() else {
        log("agent.do join after-deadline")
        done(.deadline)
        return self.nextJoin()
      }
      self.joinBusy = true
      WindowRegistry.shared.raising(intent) {
        self.joinNow(text) { cause in
          self.joinBusy = false
          done(cause)
          self.nextJoin()
        }
      }
    }
    if joinBusy { joinQueue.append(run) } else { run() }
  }

  private func nextJoin() {
    if !joinBusy, !joinQueue.isEmpty { joinQueue.removeFirst()() }
  }

  private func joinNow(_ text: String, _ done: @escaping (AppOpsCause?) -> Void) {
    guard apply.plugins.isOn(.multiplayer), let page = multiplayerPage() else { return done(.notAvailable) }
    let box = inviteBox()
    box.invite.setField(text)
    guard box.invite.card != nil else { return done(.noLink) }
    // „Connect” strony szturcha też strażnika wejścia (kliknięcie karty to gest).
    MultiplayerClassicView.connect(box, page.model, page.actions)
    Self.wait(limit: Self.joinLimit, done: done) {
      switch box.invite.joinOutcome {
      case nil: return nil
      case .sent?, .listed?: return .some(nil)
      case .badLink?: return .some(.noLink)
      case .notReady?: return .some(.notReady)
      }
    }
  }

  /// Sprawdza `check` co `reachEvery` najwyżej `limit` s: `.some(x)` kończy z `x` (nil = udało się); po limicie
  /// `not-ready`.
  static func wait(limit: TimeInterval, done: @escaping (AppOpsCause?) -> Void, check: @escaping () -> AppOpsCause??) {
    var left = Int((limit / reachEvery).rounded(.down))
    func poll() {
      if let r = check() { return done(r) }
      left -= 1
      guard left > 0 else { return done(.notReady) }
      DispatchQueue.main.asyncAfter(deadline: .now() + reachEvery, execute: poll)
    }
    poll()
  }

  /// Najdłużej czeka `reach` na stan strażnika po kliknięciu karty: ten sam budżet co włączenie
  /// Multiplayera, żeby karta (`AgentCopy.askSeconds`) i czekanie zmieściły się w terminie `app.do` (`doDeadline`).
  static let reachLimit: TimeInterval = AgentMultiplayerConfirm.limit
  /// Co ile sprawdza stan modelu.
  static let reachEvery: TimeInterval = 0.5

  /// `reach on` / `reach off` (nazwa operacji polecenia `modularos` bez zmian). `on` zdejmuje znacznik
  /// `multiplayer.serveGuardOff` i szturcha strażnika: wynik po jego odczycie. `off` zapisuje znacznik i zdejmuje port
  /// 8443 (jedyna droga, żeby wejście stało zamknięte przy włączonym Multiplayerze): wynik po poleceniu. Najwyżej
  /// `reachLimit`.
  private func reach(_ on: Bool, _ done: @escaping (Bool) -> Void) {
    guard !TestRun.isActive else { return done(false) }
    let e = entrance()
    e.hold(closed: !on)
    var left = Int((Self.reachLimit / Self.reachEvery).rounded(.down))
    func poll() {
      if on {
        switch e.health {
        case .reachable: return done(true)
        case .tailscaleMissing, .needsLogin, .foreign, .failed, .unknown, .off, .closed: return done(false)
        case .checking, .fixing: break
        }
      } else {
        switch e.serve.state {
        case .off, .idle: return done(true)
        case .failed: return done(false)
        case .working, .on: break
        }
      }
      left -= 1
      guard left > 0 else { return done(false) }
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.reachEvery, execute: poll)
    }
    poll()
  }

  /// Źródło danych tą samą drogą co ekran aplikacji (`consent set … --source app`), potem odświeżenie okna.
  private func consent(_ id: SetupConsentID, _ on: Bool, _ done: @escaping (Bool) -> Void) {
    guard let e = engine else { return done(false) }
    _ = e.start(.consentSet(id, on: on, paths: [], source: .app), onEvent: { _ in }, completion: { o, _ in
      let ok: Bool
      switch o {
      case let .finished(x): ok = x.exit == 0
      case let .plain(x, _): ok = x == 0
      case .contract, .process, .invalid: ok = false
      }
      DispatchQueue.main.async {
        SetupController.shared.loadConsents()
        done(ok)
      }
    })
  }
}
