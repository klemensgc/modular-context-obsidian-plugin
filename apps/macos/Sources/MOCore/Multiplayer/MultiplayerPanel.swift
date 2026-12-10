// Logika panelu Settings › Multiplayer (bez AppKit): trzyma `MultiplayerPaneInput`, odpytuje `status` i `peers`
// tylko przy otwartym panelu, wykonuje akcje z linii klawiszy.
//   · Przełącznik Multiplayera: `MultiplayerController.enableFromPanel/disableFromPanel` (pęk kluczy + ramka stanu
//     rurą stdin), nigdy trasa usługi. To jedyne miejsce, z którego aplikacja wysyła `enabled:true`.
//   · Nadanie roli i włączenie `ownControl`: wyłącznie `MultiplayerClient` w procesie aplikacji.
//   · Spacja na roli `off` tylko uzbraja; trasę woła `⌘↵` (albo klik), z `keyId` klucza, którego słowa pokazano.
//     Tak samo włączenie promptów z własnych Maków: spacja pokazuje skutek, `ownControl:true` dopiero `⌘↵` albo klik.
//   · `remove` i `cancel invite` pytają przez `confirm` (okno systemowe w aplikacji, przycisk domyślny = Cancel).
//   · `Try again` i `Reset key…` tylko z gestu; otwarcie panelu jedynie czyta.
//   · Panel nigdy nie czyta pęku kluczy sam (ani przy powstaniu, ani w `poll`): stan sejfu bierze z kontrolera
//     (`vaultState`, `vaultKnown`, `awaitingKeychain`), który czyta w tle. Otwarcie ekranu (`opened`) i gesty proszą
//     kontroler o jeden odczyt. W czasie odczytu sekcja mówi, że czeka na odpowiedź w oknie pęku kluczy, i nie ma
//     gestów sejfu (przełącznik, reset); gesty na ekranach od osób czekają na wynik bez skutku.
//   · Obniżenie zaufania (cofnięcie roli, wyłącznik, usunięcie, odmowa, oddanie roli) bez potwierdzonego zapisu
//     w usłudze (503 `not-saved`) zostawia jedną linię błędu i `retry`, które powtarza to samo wywołanie.
//   · Włączenie i nasłuch po stronie usługi pochodzą z `GET status`; po wyłączeniu panel czyta status, dopóki usługa
//     nie potwierdzi `enabled:false`.
//   · Lista „people”: zaproszenie osoby, przyjęcie pary innego loginu (`⌘↵` z `keyId` pokazanego kodu), pauza,
//     wznowienie, wyłącznik `acceptRequests`. Każda zmiana pary, której usługa nie zapisała (503 `not-saved`), także
//     podniesienie zaufania, zostawia jedną linię błędu i `retry` na wierszu, na którym padł gest; zmiana fokusu
//     i każdy nowy gest zdejmują `retry`. Sukces dopiero po odpowiedzi 200.
//   · Zamiar zaproszenia (Mac albo osoba) i barwę głowy osoby aplikacja pamięta sama (`memory`); usługa ich nie zna.
//   · Pytanie od osoby: `GET inbox` przy każdym odczycie (wiersz osoby `asks you`), ekran pytania (`openQuestion`) czyta
//     kartę `inbox/{id}` i woła `seen` raz. Odpowiedź i odmowa idą z `contentHash` pokazanej karty; wynik bierze się
//     z karty po odpowiedzi 200, nigdy z samego gestu. Zamaskowaną odpowiedź wysyła tylko `⌘↵` albo klik po drugiej
//     zgodzie, i to dopiero po przerwie od pokazania tekstu po maskowaniu. Niewysłany tekst zostaje w pamięci panelu
//     do zamknięcia okna. Ekran pytania otwiera się tylko przy odczytanym w tym oknie `acceptRequests:true`; przy statusie jeszcze nieznanym czeka na odczyt statusu, a przy
//     wyłączonym przyjmowaniu się nie otwiera (otwarty wraca do sekcji). Każdy odczyt karty, a z nim `seen`, idzie
//     dopiero po świeżym `GET status` z przyjmowaniem włączonym.
//   · Pytanie do osoby (`ask` na wierszu osoby): ekran osoby czyta `outbox` przy każdym odczycie i całe zadanie wiersza
//     z fokusem; listy nie trzyma u siebie. `↵` pobiera podgląd raz (drugi gest w czasie odczytu nic nie robi), wysyła
//     tylko `⌘↵` albo klik z tokenem tego podglądu, zamaskowany tekst dopiero po przerwie od pokazania maski i z drugą
//     zgodą. Wysyłka w drodze blokuje każdy następny gest wysyłki, a sukces kasuje token, więc szybki drugi gest nie
//     tworzy drugiego zadania; brak odpowiedzi usługi też kasuje token (wynik nieznany, lista mówi, czy pytanie jest
//     w kolejce). Wycofanie liczy się dopiero po 200; 503 `not-saved` zostawia jedną linię i `retry`, a wiersz bierze
//     stan z usługi (pytanie w kolejce: `cancelSaved:false`; doręczone: bez zmian), więc zostaje otwarty także po
//     wyjściu z ekranu i w nowym oknie.
//     Ekran osoby stoi tylko przy odczytanym w tym oknie `acceptRequests:true`, tak jak ekran pytania: przy wyłączonym
//     przyjmowaniu wiersz osoby nie ma `ask`, ekran się nie otwiera, a otwarty wraca do sekcji (szkic zostaje), bo
//     odpowiedzi i powody odmowy to tekst od osoby. Odpowiedzi czekają w usłudze i wracają po włączeniu.
//   · Prośba do agenta od osoby (`ask-agent`): ten sam ekran i te same strażniki co pytanie (otwiera się tylko przy
//     odczytanym `acceptRequests:true`, karta i `seen` po świeżym statusie). Lista „who answers” pochodzi z usługi
//     (`inbox/{id}/agents`) i jest czytana co odczyt; zgoda idzie wyłącznie z `⌘↵` albo kliku, ze skrótem i wyborem
//     dokładnie tego wiersza, którego zakres widać, i dopiero po przerwie od chwili, gdy ten wybór stanął na ekranie.
//     Wybór trybu zapisu jest osobnym gestem (`⌘↵` albo klik) i nie przechodzi na następną kartę. Sukces, odmowa
//     i zatrzymanie dopiero po 200; słowo wyniku zawsze z karty usługi.
//   · Prośba do agenta osoby (`⇥ ask <imię>’s agent`): ten sam ekran i te same strażniki co pytanie do osoby (podgląd
//     raz na `↵`, wysyłka tylko `⌘↵` albo klik z tokenem, maska po przerwie i z drugą zgodą, silny sekret bez wysyłki,
//     wysyłka w drodze blokuje następny gest). Sesję, do której wróci odpowiedź, wybiera `⇥` z listy usługi
//     (`outbox/sessions`); zmiana kasuje podgląd. Zatrzymanie pracującej prośby to wycofanie (`outbox/{id}/cancel`),
//     słowo `stopped` dopiero z potwierdzeniem tamtego Maca.
import CoreGraphics
import Foundation

public final class MultiplayerPanel {
  public private(set) var input: MultiplayerPaneInput
  public var onChange: (() -> Void)?
  /// Etap 5, strona Multiplayera w oknie ustawień: Remove i Cancel invite bez okna potwierdzenia (to obniżenie
  /// zaufania, w każdej chwili do odwrócenia nowym zaproszeniem), a prompty z własnych Maków i rola Maca jednym
  /// kliknięciem (skutek stoi w zdaniu obok przełącznika). Kolumna przy wcięciu zostaje przy dwóch krokach.
  public var oneClick = false
  /// Etap 5 (flaga `multiplayer.tailscaleIdentity`): login Tailscale adresu pary z `tailscale whois` aplikacji; nil =
  /// brak (wtedy „Trust new key” i „Pair” idą jak dotąd, po porównaniu kodu). Usługa i tak sprawdza login i klucz.
  public var tailscaleLogin: ((MultiplayerPeer) -> String?)?

  private let controller: MultiplayerController
  private let client: MultiplayerClient
  private let copy: (String) -> Void
  private let confirm: (_ title: String, _ detail: String, _ button: String, _ done: @escaping (Bool) -> Void) -> Void
  private let log: (String) -> Void
  /// `keyId` pokazany przy uzbrojeniu roli (nadanie idzie dokładnie z nim).
  private var armedKeyId: String?
  /// Nowy klucz pary, którego słowa pokazuje jej wiersz: `⌘↵` potwierdza wyłącznie jego.
  private var shownCandidate: [String: String] = [:]
  /// Pary, którym nowy klucz zmienił się od ostatniego odczytu: pierwsze `⌘↵` każe tylko porównać słowa ponownie.
  private var candidateMoved: Set<String> = []
  /// Do kiedy `⌘↵` nie potwierdza klucza pary, której kandydat się zmienił (liczone od pokazania nowych słów i od
  /// pierwszego `⌘↵`): podwójne naciśnięcie nie przypina klucza bez porównania.
  private var candidateQuietUntil: [String: Date] = [:]
  static let candidateQuiet: TimeInterval = 1
  private var open = false
  /// Pary, którym rolę zdjął gest w tym panelu (wtedy zniknięcie roli nie jest „turned off remotely”).
  private var localDrops: Set<String> = []
  /// Wywołanie do powtórzenia po 503 `not-saved`.
  private var retryCall: (() -> Void)?
  private let memory: FlagStorage?
  private let later: (TimeInterval, @escaping () -> Void) -> Void
  /// Pierwszy świadomy gest Multiplayera w tym panelu (Turn on, Invite, przyjęcie albo potwierdzenie pary): aplikacja
  /// rusza wtedy pełnym Multiplayerem, zanim gest dotknie sejfu (cichy start do tej chwili).
  private let gesture: () -> Void
  /// Stan pary w chwili, gdy tamten Mac nie dostał zaproszenia albo przyjęcia (wpis znika przy zmianie stanu).
  private var undeliveredAt: [String: String] = [:]
  /// Licznik zdań, które gasną same (odmowa zaproszenia): starsze wygaszenie nie zdejmuje nowszego zdania.
  private var flashSeq = 0
  /// Pary zaproszone w tym oknie (ich zamiaru nie kasuje odczyt, który wyprzedził odpowiedź na zaproszenie).
  private var freshIntents: Set<String> = []
  private let now: () -> Date
  private let zone: TimeZone
  /// Pytania, dla których `seen` już poszło z tego panelu.
  private var seenSent: Set<String> = []
  /// Niewysłane odpowiedzi według pytania (do zamknięcia okna).
  private var drafts: [String: String] = [:]
  /// Pytanie, o które poproszono, zanim panel odczytał status (otwiera się po `acceptRequests:true`).
  private var pendingQuestion: String?
  /// Niewysłane pytania według osoby (do zamknięcia okna).
  private var askDrafts: [String: String] = [:]
  /// Ostatnio wybrany wykonawca według osoby (`session:<sid>` albo `codex:<ścieżka projektu, jak ją pokazano>`; trybu
  /// nie ma).
  private var answererMemory: [String: String] = [:]
  /// Sesja, do której ostatnio wracała odpowiedź agenta osoby (`peerId` → `sid`); pomijana, gdy jej nie ma na liście.
  private var returnMemory: [String: String] = [:]
  /// Szkic agenta według wiadomości (karta pod wcięciem). Powstaje wyłącznie z kliknięcia „Draft with agent” i zostaje
  /// do odpowiedzi albo odmowy, także po zamknięciu karty (usługa trzyma go tak samo).
  private var answerDrafts: [String: MultiplayerAnswerDraftModel] = [:]
  /// Pisanie poprawia szkic (po kliknięciu w jego tekst), nie pole odpowiedzi.
  public private(set) var draftEditing = false
  /// Tarcza przy imieniu na karcie wiadomości rozwinięta: tożsamość nadawcy i zakres z usługi.
  public private(set) var shieldOpen = false

  public init(controller: MultiplayerController, client: MultiplayerClient, command: String, thisMac: String,
              serviceTooOld: Bool = false, copy: @escaping (String) -> Void = { _ in },
              confirm: @escaping (String, String, String, @escaping (Bool) -> Void) -> Void = { _, _, _, d in d(false) },
              log: @escaping (String) -> Void = { _ in }, memory: FlagStorage? = nil, selfVersion: String? = nil,
              gesture: @escaping () -> Void = {},
              later: @escaping (TimeInterval, @escaping () -> Void) -> Void = { t, f in
                DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) },
              now: @escaping () -> Date = Date.init, zone: TimeZone = .current) {
    self.now = now
    self.zone = zone
    self.controller = controller
    self.client = client
    self.copy = copy
    self.confirm = confirm
    self.log = log
    self.memory = memory
    self.later = later
    self.gesture = gesture
    input = MultiplayerPaneInput(vault: controller.vaultState, gate: controller.gateDecision, serviceTooOld: serviceTooOld,
                                 command: command, thisMac: thisMac)
    input.disablePending = controller.status.disablePending
    input.selfVersion = selfVersion
    input.intents = memory?.object(forKey: MultiplayerPeopleLook.intentKey) as? [String: String] ?? [:]
    input.metals = memory?.object(forKey: MultiplayerPeopleLook.metalKey) as? [String: String] ?? [:]
    answererMemory = memory?.object(forKey: MultiplayerPeopleLook.answererKey) as? [String: String] ?? [:]
    returnMemory = memory?.object(forKey: MultiplayerPeopleLook.returnKey) as? [String: String] ?? [:]
    controller.observe(self) { [weak self] in self?.keychainChanged() }
  }

  public var model: MultiplayerPaneModel {
    if let w = keychainWait, input.question == nil, input.agent == nil, input.person == nil {
      return Self.waitModel(w, input)
    }
    return Self.model(input, zone: zone)
  }

  /// Sekcja czeka na pęk kluczy: odczyt w toku albo w tym przebiegu jeszcze żadnego odczytu.
  public enum KeychainWait: Equatable, Sendable { case answer, notRead }
  /// Co mówi sekcja, dopóki kontroler nie zna stanu pęku (nil = zna).
  private var keychainWait: KeychainWait? {
    if controller.awaitingKeychain { return .answer }
    return controller.vaultKnown ? nil : .notRead
  }

  public static let waitState = "waiting for Keychain"
  public static let waitAnswer = "Waiting for your answer in the macOS keychain window."
  public static let waitNotRead = "This Mac’s key hasn’t been read from Keychain yet."
  public static let waitNothing = "Nothing is sent or taken until it is."

  /// Sekcja w czasie odczytu pęku: prawdziwe zdanie, bez przełącznika i resetu (gest pisałby do pęku, na którego
  /// odpowiedź właśnie czekamy). Przed pierwszym odczytem `check again` prosi kontroler o jeden odczyt.
  public static func waitModel(_ w: KeychainWait, _ i: MultiplayerPaneInput) -> MultiplayerPaneModel {
    var m = MultiplayerPaneModel(title: MultiplayerPane.title, state: waitState, stateTone: .amber, lines: [], keys: [],
                                 sentence: nil, focusOrder: [.title], focus: .title)
    switch w {
    case .answer:
      m.lines = [.text(waitAnswer, .tx2), .text(waitNothing, .tx2)]
    case .notRead:
      m.lines = [.text(waitNotRead, .tx2), .text(waitNothing, .tx2)]
      m.keys = [MPKey(.cmdR, "⌘R", "check again", .checkAgain)]
    }
    return m
  }

  /// Gesty, które piszą w pęku kluczy albo zależą od jego stanu: w czasie odczytu nie działają.
  private static func needsKeychain(_ a: MPAction) -> Bool {
    switch a {
    case .turnOn, .turnOff, .armReset, .confirmReset, .tryAgain: return true
    default: return false
    }
  }

  /// Początek albo koniec odczytu pęku w kontrolerze: stan sejfu do modelu, a po wyniku (przy otwartym panelu)
  /// świeży odczyt usługi.
  private func keychainChanged() {
    let was = input
    readVault()
    if !gestureReading, !controller.awaitingKeychain, let h = held {
      held = nil
      // Gest wykonuje się tylko na ekranie, na którym go zrobiono (ten sam cel, krok i treść); inaczej przepada.
      if h.screen == heldScreen() {
        perform(h.action, afterRead: true)
      } else {
        readVault()
        if !MultiplayerPane.isOn(input) { dropScreensFromPeople() }
      }
    }
    onChange?()
    if open, !controller.awaitingKeychain, was.vault != input.vault || was.disablePending != input.disablePending { poll() }
  }

  /// Karta pytania po prawej pod wcięciem (szerokość 300…360 pt): ten sam stan i te same akcje co ekran w Ustawieniach,
  /// inny tylko tytuł, słowo przy `esc` po wyniku i dopasowanie zdań do szerokości. Pytanie czekające na pierwszy
  /// odczyt statusu: karta `…` z samym `esc`, bez niczego od osoby. nil = nie stoi ani nie czeka żadne pytanie.
  public func questionModel(notch width: CGFloat) -> MultiplayerPaneModel? {
    if let q = input.question { return MultiplayerQuestionPane.make(q, now: input.now, zone: zone, notch: width) }
    if let p = pendingQuestion {
      return MultiplayerQuestionPane.make(MPQuestionState(id: p), now: input.now, zone: zone, notch: width)
    }
    return nil
  }

  /// Karta wiadomości po prawej pod wcięciem (szerokość 300…360 pt): ten sam stan pytania co ekran w Ustawieniach
  /// i szkic agenta tej wiadomości. Pytanie czekające na pierwszy odczyt statusu: karta `…` z samym „Later”. nil = nie
  /// stoi ani nie czeka żadne pytanie.
  public func messageScreen(width: CGFloat, measure: RightMessageMeasure = RightMessage.estimate) -> RightMessageScreen? {
    let q: MPQuestionState
    if let x = input.question { q = x } else if let p = pendingQuestion { q = MPQuestionState(id: p) } else { return nil }
    return RightMessage.screen(q, draft: answerDrafts[q.id], editing: draftEditing, shieldOpen: shieldOpen, now: input.now,
                               zone: zone, width: width, measure: measure)
  }

  /// Szkic agenta wiadomości na karcie (nil = nikt nie kliknął „Draft with agent”).
  public var answerDraft: MultiplayerAnswerDraftModel? { input.question.flatMap { answerDrafts[$0.id] } }

  /// Klik w przycisk albo element karty wiadomości. Działa tylko to, co karta rysuje teraz (klik w przycisk sprzed
  /// zmiany stanu nic nie robi). Odpowiedź, odmowa i druga zgoda idą tą samą drogą co ekran w Ustawieniach (`perform`);
  /// szkic startuje wyłącznie stąd, z kliknięcia, i nic nie wysyła. `later` bez pytania zamyka kartę.
  public func messageRun(_ a: RightMessageAction) -> MPQuestionKey {
    guard let q = input.question else { return a == .later || a == .done ? .close : .taken }
    guard let sc = messageScreen(width: SurfaceTokens.width) else { return .taken }
    let stands: Bool
    switch a {
    case .shield: stands = sc.shield
    case .editDraft: stands = sc.bubbles.contains { $0.editable }
    case .sendReply:
      stands = sc.parts.contains { if case .field(_, _, true, true, _, _) = $0 { return true } else { return false } }
    default: stands = sc.buttons.contains { $0.action == a }
    }
    guard stands else { return .taken }
    switch a {
    case .shield:
      shieldOpen.toggle()
      onChange?()
    case .editDraft:
      draftEditing = true
      onChange?()
    case .later, .done: perform(.later)
    case .decline: perform(.armDecline)
    case .sendReply: perform(.sendAnswer)
    case .sendAsShown: perform(.sendAsShown)
    case .edit, .back: perform(.back)
    case .sendDecline: perform(.sendDecline)
    case .retry: perform(.retry)
    case .copy: perform(MultiplayerQuestionPane.outcome(q, now: input.now) == "answered" ? .copyAnswer : .copyText)
    case .draft, .tryAgain, .draftAgain: gated { [weak self] in self?.startDraft() }
    case .send: gated { [weak self] in self?.sendDraft() }
    case .stop: answerDrafts[q.id]?.stop()
    case .discard:
      draftEditing = false
      answerDrafts[q.id]?.discard()
    }
    return .taken
  }

  /// Szkic wiadomości w stanie końcowym (odpowiedź, odmowa, wygaśnięcie, koniec prośby): model znika razem z nim.
  private func forgetAnswerDraft(_ id: String) {
    guard let d = answerDrafts.removeValue(forKey: id) else { return }
    d.sent()
    if input.question?.id == id { draftEditing = false }
  }

  /// Reset panelu: szkice znikają z modelu; szkic w trakcie pisania dostaje stop (wykonawca nie pracuje dla nikogo).
  private func dropAnswerDrafts() {
    for d in answerDrafts.values {
      if d.isDrafting { d.stop() }
      d.sent()
    }
    answerDrafts = [:]
  }

  /// Szkic zasłania pole odpowiedzi (agent czyta albo szkic gotowy): pisanie i `⌘↵` nie trafiają do ukrytego pola.
  private func draftCovers(_ q: MPQuestionState) -> Bool {
    guard let d = answerDrafts[q.id] else { return false }
    return d.isDrafting || d.phase == .ready
  }

  /// Gest karty wiadomości poza linią klawiszy: najpierw świeży odczyt sejfu (jak `perform`); Multiplayer wyłączony poza
  /// panelem zdejmuje ekran, zanim cokolwiek pójdzie do usługi. Przy odczycie pęku w toku gest przepada.
  private func gated(_ f: () -> Void) {
    if controller.awaitingKeychain { return }
    gestureReading = true
    controller.readByGesture()
    gestureReading = false
    if controller.awaitingKeychain { return }
    readVault()
    if !MultiplayerPane.isOn(input) { dropScreensFromPeople(); return }
    dropRetry()
    f()
  }

  /// „Draft with agent”, „Draft again” i „Try again”: szkic z hashem pokazanej karty, tylko przy otwartej wiadomości.
  private func startDraft() {
    guard let q = input.question, q.step == .answer, !q.saving, let c = q.card, c.isOpen,
          MultiplayerQuestionPane.outcome(q, now: input.now) == nil else { return }
    let m = answerDrafts[q.id] ?? {
      let m = MultiplayerAnswerDraftModel(client: client, taskId: q.id,
                                          after: { [weak self] ms, f in self?.later(Double(ms) / 1000, f) })
      m.onChange = { [weak self] in self?.onChange?() }
      answerDrafts[q.id] = m
      return m
    }()
    draftEditing = false
    m.start(contentHash: c.contentHash)
  }

  /// „Send”: tekst szkicu (po poprawkach) istniejącą drogą odpowiedzi; zamaskowany czeka na drugą zgodę.
  private func sendDraft() {
    guard let q = input.question, q.step == .answer, !q.saving, let c = q.card, c.isOpen,
          MultiplayerQuestionPane.outcome(q, now: input.now) == nil, let d = answerDrafts[q.id], d.canSend,
          d.text.count <= MultiplayerQuestionPane.answerMax else { return }
    draftEditing = false
    let text = d.text
    setQ { $0.draftText = text }
    sendAnswer(q.id, hash: c.contentHash, text: text, confirm: nil, masked: nil)
  }

  /// Pole pytania do osoby otwarte przez `openAsk` (powierzchnia People): ten sam model co ekran osoby w Ustawieniach,
  /// tylko przy włączonym Multiplayerze, odczytanym `acceptRequests:true` i bez pytania od osoby na tym panelu. Osobno
  /// od `questionModel`, więc karta pytania nigdy nie rysuje pola pytania do osoby. nil = pole nie stoi.
  public func askModel(notch width: CGFloat) -> MultiplayerPaneModel? {
    guard input.question == nil, input.agent == nil, pendingQuestion == nil, let a = input.person, MultiplayerPane.isOn(input),
          let s = input.status, Self.accepting(s) else { return nil }
    return MultiplayerPersonPane.make(input, a, zone: zone)
  }

  /// Pole wiadomości w wątku rozmowy pod wcięciem (powierzchnia People), etap 3: zawsze do agenta drugiej osoby
  /// (`ask-agent`, MULTIPLAYER-OD-NOWA §6 interpretacja 2), bez sesji powrotu (odpowiedź wraca do rozmowy). Starsze
  /// wydanie po drugiej stronie pokazuje to jako prośbę do agenta z wyborem sesji (stary mechanizm). Pytanie do samej
  /// osoby (`ask-person`) zostaje w protokole dla starszych wydań i próśb systemowych, ale nie ma go w polu. Te same
  /// strażniki co `openPerson` (para aktywna, odczytany status z przyjmowaniem); nic nie wysyła. false = pole nie
  /// stanęło (status jeszcze nieodczytany).
  @discardableResult
  public func openAsk(_ peerId: String) -> Bool {
    openPerson(peerId, kind: .agent, rememberReturn: false)
    return input.person?.peerId == peerId && input.person?.kind == .agent
  }

  /// Etap 3: wiadomość z pola People, w której usługa zakryła fragment (hasło, klucz o słabym kształcie), wychodzi od
  /// razu z drugą zgodą (`confirm` z podglądu): gest człowieka (Enter albo strzałka) już padł, a wątek pokazuje
  /// „1 item hidden · Show”. Mocny sekret dalej blokuje (podgląd bez tokenu). Bez przerwy `reconfirmPauseMs`: tylko
  /// przy podglądzie, który uzbroił przepływ People (`RightPeopleAskFlow`).
  public func sendMaskedNow() {
    guard let a = input.person, a.focus == .field, canEdit(a), let p = a.preview, !p.blocked, p.hits > 0, let token = p.token,
          let c = p.confirm, MultiplayerPersonPane.askable(peer(a.peerId), input) else { return }
    postQuestion(a.peerId, kind: a.kind, token: token, confirm: c)
  }

  /// Etap 3: wiadomość zapisana w kolejce (200 z `outbox/send`): zadanie i osoba. People trzyma po nim oryginał tekstu
  /// z zakrytym fragmentem w pamięci aplikacji.
  public var onSent: ((_ taskId: String, _ peerId: String) -> Void)?

  /// Karta pytania pod wcięciem ma co pokazać: pytanie albo prośba do agenta stoi, albo czeka na pierwszy odczyt
  /// statusu.
  public var questionCardStands: Bool { input.question != nil || input.agent != nil || pendingQuestion != nil }

  /// Karta prośby do Twojego agenta pod wcięciem (nil = nie stoi żadna prośba albo Multiplayer wyłączony). Model ten sam
  /// co ekran zgody w Ustawieniach; `doing` daje zdanie wiersza agenta we wcięciu po nazwie sesji.
  public func requestCard(doing: (String) -> String? = { _ in nil }) -> RightRequestCard? {
    guard MultiplayerPane.isOn(input), let r = input.agent else { return nil }
    return RightRequest.make(r, model: model, now: input.now, doing: doing)
  }

  /// Klik w przycisk karty prośby pod wcięciem: ta sama akcja co pozycja linii klawiszy ekranu zgody i tylko wtedy,
  /// gdy stoi tam teraz (`Allow` = `allowAgent` ze strażnikami panelu: wybór pod fokusem, skrót zgody, przerwa od
  /// pokazania). Wybór innej sesji to klik w jej wiersz (`focus(.answerer)`), jak w Ustawieniach. `later` zamyka kartę.
  public func requestRun(_ a: MPAction) -> MPQuestionKey {
    guard let r = input.agent else { return .close }
    // W czasie zapisu zgody karta zostaje (wynik zapisu musi trafić na nią), jak ekran zgody w Ustawieniach.
    if a == .later { return r.saving ? .taken : .close }
    let m = model
    // Hamulec nie stoi w linii klawiszy: „Stop” działa wtedy, gdy ikona hamulca jest czynna.
    let brake = m.brake.map { $0.enabled && $0.action == a } ?? false
    guard brake || m.keys.contains(where: { $0.action == a }) else { return .taken }
    guard requestShows(a, brake: brake) else { return .taken }
    perform(a)
    return .taken
  }

  /// Akcja, którą karta prośby pod wcięciem rysuje teraz jako czynny element. Karta pokazuje wyłącznie wiersze sesji
  /// Claude Code, ich zakres i odmowę; kroki Codexa (projekt, tryb, zapis plików) żyją tylko w Ustawieniach, więc
  /// z karty nie da się do nich wejść ani ich zatwierdzić — ani przyciskiem, ani klawiszem.
  private func requestShows(_ a: MPAction, brake: Bool) -> Bool {
    guard let r = input.agent, let c = requestCard() else { return false }
    switch a {
    case .later: return true
    case .allowAgent: return c.canAllow
    // Etap 2: agent, który odpowiada innym (przyciski karty; ta sama droga co klawisze).
    case .allowSuperagent, .alwaysAllowSuperagent: return c.canAllowAgent
    case .startAgent: return c.canStart
    case .armOwnerReply: return c.phase == .ownerAsk && r.step == .card
    case .sendOwnerReply: return r.step == .ownerReply
    case .sendHeldAnswer: return c.phase == .held
    case .armDecline: return c.canDecline && r.step == .card
    case .sendDecline: return r.step == .reason
    // Z kroku poza kartą zawsze da się wrócić (wyjście z każdego stanu).
    case .back: return r.step != .card
    case .stopWork: return brake || c.canStop
    case .retry: return c.canRetry
    default: return false
    }
  }

  /// Klawisz z okna karty pytania pod wcięciem. Do `key` (trasa ekranu w Ustawieniach) idzie wyłącznie przy stojącym
  /// pytaniu; bez niego (pytanie czeka na status, odczyt statusu zawiódł) żaden klawisz nie dociera do sekcji
  /// Multiplayera: `esc` zamyka kartę, skróty systemu przechodzą dalej, reszta jest połykana bez skutku. Prośba do
  /// agenta ma własną, węższą trasę (`requestKey`).
  public func questionKey(_ e: MPKeyEvent, pasteboard: () -> String? = { nil }) -> MPQuestionKey {
    if let r = input.agent { return requestKey(e, r, pasteboard: pasteboard) }
    guard input.question != nil else {
      switch MPKeyRoute.of(e, textField: false) {
      case .press(.esc): return .close
      case .ignore: return .ignored
      default: return .taken
      }
    }
    return key(e, pasteboard: pasteboard) ? .taken : .ignored
  }

  /// Klawisze karty prośby pod wcięciem: tylko to, co karta rysuje. `esc` zdejmuje zdanie stanu albo robi to, co stoi
  /// w linii (`later`, `back`); pisanie, `⌫` i wklejanie tylko w polu powodu odmowy; `↑↓` wyłącznie po wierszach sesji
  /// na karcie; każdy inny klawisz z linii ekranu zgody przechodzi przez te same strażniki co przyciski karty
  /// (`requestShows`: `⌘↵` zgadza się tylko wtedy, gdy czynny jest „Allow”). Reszta jest połykana bez skutku.
  private func requestKey(_ e: MPKeyEvent, _ r: MPAgentRequestState, pasteboard: () -> String?) -> MPQuestionKey {
    let field = r.step == .reason
    switch MPKeyRoute.of(e, textField: field) {
    case .ignore: return .ignored
    case .swallow: return .taken
    case let .type(t):
      if field { type(t) }
      return .taken
    case .backspace:
      if field { backspace() }
      return .taken
    case .paste:
      if field, let t = pasteboard(), !t.isEmpty { type(t) }
      return .taken
    case let .press(s):
      switch s {
      case .up: requestMove(-1)
      case .down: requestMove(1)
      case .esc where r.sentence != nil && !r.saving:
        dropRetry()
        setR { $0.sentence = nil; $0.retry = false }
      case .esc:
        if let k = model.keys.first(where: { $0.stroke == .esc }), requestShows(k.action, brake: false) { perform(k.action) }
      case .cmdPeriod:
        if let b = model.brake, b.enabled { _ = requestRun(b.action) }
      default:
        if let k = model.keys.first(where: { $0.stroke == s }) { _ = requestRun(k.action) }
      }
      return .taken
    }
  }

  /// `↑↓` na karcie pod wcięciem: tylko po wierszach sesji Claude Code (wiersze Codexa karta nie rysuje).
  private func requestMove(_ d: Int) {
    guard let r = input.agent, !r.saving, r.step == .card, agentOpen(r) else { return }
    let sessions = MultiplayerAgentRequestPane.order(r).filter { if case .session = $0 { return true } else { return false } }
    guard !sessions.isEmpty else { return }
    guard let i = r.focus.flatMap({ sessions.firstIndex(of: $0) }) else {
      agentSelect(d > 0 ? sessions[0] : sessions[sessions.count - 1])
      return
    }
    agentSelect(sessions[max(0, min(sessions.count - 1, i + d))])
  }

  /// Klik w pozycję linii klawiszy karty pytania pod wcięciem: to samo co klawisz obok, tylko przy stojącym pytaniu
  /// i tylko akcja, która stoi teraz w linii klawiszy pytania (klik w kartę sprzed zmiany stanu nic nie robi).
  /// `esc` idzie drogą klawisza (najpierw zdejmuje zdanie stanu); bez pytania zamyka kartę. Prośba do agenta ma
  /// własne przyciski (`requestRun`).
  public func questionRun(_ k: MPKey) -> MPQuestionKey {
    guard input.question != nil else { return k.stroke == .esc ? .close : .taken }
    if k.stroke == .esc { press(.esc); return .taken }
    guard model.keys.contains(where: { $0.stroke == k.stroke && $0.action == k.action }) else { return .taken }
    perform(k.action)
    return .taken
  }

  /// Model z danych panelu. Ekran osoby tylko przy odczytanym `acceptRequests:true`: bez niego widać sekcję, nigdy
  /// odpowiedzi ani powodów odmowy od osoby.
  static func model(_ input: MultiplayerPaneInput, zone: TimeZone) -> MultiplayerPaneModel {
    // Wyłączony Multiplayer nie rysuje niczego od osoby, nawet gdy ekran jeszcze nie zszedł z danych panelu.
    let on = MultiplayerPane.isOn(input)
    if on, let r = input.agent { return MultiplayerAgentRequestPane.make(r, now: input.now, zone: zone) }
    if on, let q = input.question { return MultiplayerQuestionPane.make(q, now: input.now, zone: zone) }
    if let a = input.person, MultiplayerPane.isOn(input), let s = input.status, accepting(s) {
      return MultiplayerPersonPane.make(input, a, zone: zone)
    }
    return MultiplayerPane.make(input)
  }

  private var nowMs: Double { now().timeIntervalSince1970 * 1000 }

  /// Zegar sekundowy przy otwartym panelu: odliczanie do wygaśnięcia pytania.
  public func tick() { set { $0.now = nowMs } }

  /// Zgoda na powiadomienia systemowe (aplikacja pyta system; tu tylko stan do jednej linii pod `people`).
  public func setNotificationsOff(_ off: Bool) { set { $0.notificationsOff = off } }

  // MARK: cykl życia (odpytywanie tylko przy otwartym panelu)

  /// - Parameter refresh: odświeżenie stanu Multiplayera w usłudze (okno Ustawień); karta pytania pod wcięciem tylko
  ///   czyta (`false`).
  public func opened(refresh: Bool = true) {
    open = true
    if refresh { controller.readByGesture() }
    readVault()
    poll()
  }

  public func closed() {
    open = false
    held = nil
    input.resetArmed = false
    input.roleArmed = nil
    armedKeyId = nil
    shownCandidate = [:]
    candidateMoved = []
    candidateQuietUntil = [:]
    retryCall = nil
    input.retry = false
    input.retryFocus = nil
    input.undelivered = [:]
    undeliveredAt = [:]
    input.question = nil
    input.agent = nil
    drafts = [:]
    shieldOpen = false
    draftEditing = false
    dropAnswerDrafts()
    input.person = nil
    askDrafts = [:]
    // Status z poprzedniego otwarcia okna nie przepuszcza niczego: po otwarciu liczy się dopiero nowy odczyt.
    input.status = nil
    pendingQuestion = nil
  }

  public func setServiceTooOld(_ v: Bool) { set { $0.serviceTooOld = v } }

  /// Co 2 s przy otwartym panelu: stan sejfu z kontrolera (bez pęku kluczy), `status`, `peers`.
  public func poll() {
    guard open else { return }
    readVault()
    let on = MultiplayerPane.isOn(input)
    // Wyłączony Multiplayer: nic od osób na żadnym ekranie (pytanie, prośba do agenta, ekran osoby); szkice zostają.
    if !on {
      pendingQuestion = nil
      dropScreensFromPeople()
    }
    guard on || input.awaitingOff || input.disablePending else {
      set { $0.status = nil; $0.peers = []; $0.person = nil }
      return
    }
    let shown = input.question?.id
    let shownAgent = input.agent?.id
    client.status { [weak self] r in
      guard let self else { return }
      switch r {
      case let .success(s):
        let opened = self.applyStatus(s)
        // Karta pytania i lista wysłanych na ekranie osoby: po świeżym statusie z włączonym przyjmowaniem.
        if !opened, let id = shown, self.input.question?.id == id, Self.accepting(s) { self.readCard(id) }
        if !opened, let id = shownAgent, self.input.agent?.id == id, Self.accepting(s) { self.readAgentCard(id) }
        if Self.accepting(s) { self.readOutbox(); self.readSessions() }
      case .failure(.refused(404, _)):
        // Usługa bez klucza nie ma czego słuchać: wyłączenie potwierdzone.
        self.set { $0.status = nil; $0.awaitingOff = false }
      case .failure: self.set { $0.status = nil }
      }
    }
    guard on else { set { $0.peers = [] }; return }
    client.peers { [weak self] r in
      guard let self, case let .success(p) = r else { return }
      let drops = self.localDrops
      self.localDrops = drops.filter { id in p.contains { $0.peerId == id && $0.role == "own" } }
      self.noteCandidates(p)
      self.set {
        for old in $0.peers where old.role == "own" && old.state == "active" && !drops.contains(old.peerId) {
          if let now = p.first(where: { $0.peerId == old.peerId }), now.state == "active", now.role != "own" {
            $0.remoteOff.insert(old.peerId)
          }
        }
        $0.remoteOff = $0.remoteOff.filter { id in p.contains { $0.peerId == id && $0.state == "active" && $0.role != "own" } }
        $0.peers = p
        if let a = $0.roleArmed, !p.contains(where: { $0.peerId == a && $0.state == "active" }) { $0.roleArmed = nil }
      }
      self.afterPeers(p)
    }
    client.inbox { [weak self] r in
      guard let self, case let .success(rows) = r else { return }
      let t = self.nowMs
      for r in rows where !MultiplayerInboxCard.openStates.contains(r.state) { self.forgetAnswerDraft(r.id) }
      self.set { $0.inbox = rows.filter { MultiplayerInboxRow.shownKinds.contains($0.kind) }; $0.inboxAt = t; $0.now = t }
      self.placeInQueue()
    }
  }

  /// Przyjmowanie pytań od osób włączone według tego odczytu statusu.
  private static func accepting(_ s: MultiplayerStatus) -> Bool { s.enabled && s.acceptRequests }

  /// Odczytany status do modelu. Przy wyłączonym przyjmowaniu ekran pytania i ekran osoby znikają (szkice zostają),
  /// a pytanie czekające na status przepada; przy włączonym czekające pytanie się otwiera (wynik: czy otworzono).
  @discardableResult
  private func applyStatus(_ s: MultiplayerStatus) -> Bool {
    let on = Self.accepting(s)
    set {
      $0.status = s
      if !s.enabled { $0.awaitingOff = false }
    }
    // Przy wyłączonym przyjmowaniu nic od osoby nie stoi na ekranie.
    if !on { dropScreensFromPeople() }
    guard let id = pendingQuestion else { return false }
    pendingQuestion = nil
    guard on, open else { return false }
    show(id)
    if input.agent?.id == id { readAgentCard(id) } else { readCard(id) }
    return true
  }

  /// Zdejmuje każdy ekran z tekstem od osoby: pytanie, prośbę do agenta i ekran osoby (jej odpowiedzi i powody odmowy).
  /// Niewysłane szkice zostają do zamknięcia okna. Fokus na wierszu osoby albo na przełączniku przyjmowania, gdy stoją
  /// w kolejności; inaczej na tytule. Jedna droga dla wyłączonego przyjmowania i wyłączonego Multiplayera.
  private func dropScreensFromPeople() {
    guard input.question != nil || input.agent != nil || input.person != nil else { return }
    held = nil
    if let q = input.question, !q.answer.isEmpty { drafts[q.id] = q.answer }
    if let a = input.person, !a.text.isEmpty { askDrafts[Self.draftKey(a)] = a.text }
    set {
      let person = $0.person?.peerId
      $0.question = nil
      $0.agent = nil
      $0.person = nil
      let order = MultiplayerPane.focusOrder($0)
      if let p = person, order.contains(.person(p)) { $0.focus = .person(p) }
      else { $0.focus = order.contains(.peopleSwitch) ? .peopleSwitch : .title }
    }
  }

  /// Po odczycie par: wpisy „nie doręczono” tylko do zmiany stanu pary, barwa głowy dla każdej nowej osoby, fokus na
  /// wierszu, który przeszedł do drugiej listy albo zniknął.
  /// Zapamiętuje nowy klucz każdej pary w `key-changed`, którego słowa wiersz pokaże. Inny niż pokazany wcześniej
  /// (w tym oknie albo w poprzednim odczycie) = słowa porównane przez człowieka już nie są tymi na ekranie.
  private func noteCandidates(_ p: [MultiplayerPeer]) {
    var next: [String: String] = [:]
    var moved = false
    for x in p where x.state == "key-changed" {
      guard let k = x.candidateKeyId else { continue }
      let before = shownCandidate[x.peerId] ?? peer(x.peerId).flatMap { $0.state == "key-changed" ? $0.candidateKeyId : nil }
      if let before, before != k {
        candidateMoved.insert(x.peerId); moved = true
        candidateQuietUntil[x.peerId] = now().addingTimeInterval(Self.candidateQuiet)
      }
      next[x.peerId] = k
    }
    shownCandidate = next
    candidateMoved = candidateMoved.filter { next[$0] != nil }
    candidateQuietUntil = candidateQuietUntil.filter { next[$0.key] != nil }
    if moved { flash(Self.candidateMovedText) }
  }
  static let candidateMovedText = "the new code changed · compare it again"

  private func afterPeers(_ p: [MultiplayerPeer]) {
    undeliveredAt = undeliveredAt.filter { id, st in p.contains { $0.peerId == id && $0.state == st } }
    // Wpisy usuniętych par znikają; zamiar zapisany w tym oknie zostaje, nawet gdy odczyt wyprzedził zaproszenie.
    let known = Set(p.map(\.peerId))
    let intents = input.intents.filter { known.contains($0.key) || freshIntents.contains($0.key) }
    var metals = input.metals.filter { known.contains($0.key) || freshIntents.contains($0.key) }
    for x in p where MultiplayerPane.isPerson(x, intents: intents) && metals[x.peerId] == nil {
      metals[x.peerId] = MultiplayerPeopleLook.next(used: metals)
    }
    if metals != input.metals { memory?.set(metals, forKey: MultiplayerPeopleLook.metalKey) }
    if intents != input.intents { memory?.set(intents, forKey: MultiplayerPeopleLook.intentKey) }
    set {
      $0.undelivered = $0.undelivered.filter { undeliveredAt[$0.key] != nil }
      $0.metals = metals
      $0.intents = intents
      let order = MultiplayerPane.focusOrder($0)
      if !order.contains($0.focus) {
        switch $0.focus {
        case let .mac(id) where order.contains(.person(id)): $0.focus = .person(id)
        case let .person(id) where order.contains(.mac(id)): $0.focus = .mac(id)
        case .personName: $0.focus = .personField
        default: $0.focus = .title
        }
      }
    }
  }

  /// Stan sejfu z ostatniego odczytu kontrolera. Pęk kluczy nie jest tu dotykany.
  private func readVault() {
    let v = controller.vaultState
    let g = controller.gateDecision
    let pending = controller.status.disablePending
    if v != input.vault || g != input.gate || pending != input.disablePending {
      set { $0.vault = v; $0.gate = g; $0.disablePending = pending }
    }
  }

  // MARK: klawisze i pole

  /// Fokus w polu tekstu: ekran pytania (pole odpowiedzi albo powodu) albo pole w sekcji.
  public var textFieldFocused: Bool {
    if let r = input.agent { return r.step == .reason || r.step == .ownerReply }
    if let a = input.person { return a.focus == .field }
    return input.question != nil || [.field, .personField, .personName].contains(input.focus)
  }

  /// Zdarzenie klawiatury z widoku (`MPKeyRoute`); wynik: czy panel je wziął. `pasteboard` czyta schowek przy `⌘V`.
  @discardableResult
  public func key(_ e: MPKeyEvent, pasteboard: () -> String? = { nil }) -> Bool {
    switch MPKeyRoute.of(e, textField: textFieldFocused) {
    case let .press(s): press(s)
    case let .type(t): type(t)
    case .backspace: backspace()
    case .paste: if let t = pasteboard(), !t.isEmpty { type(t) }
    case .swallow: break
    case .ignore: return false
    }
    return true
  }

  /// Klawisz: ↑↓ działają zawsze; reszta tylko, gdy taka pozycja stoi w linii klawiszy wiersza z fokusem.
  public func press(_ s: MPStroke) {
    if let r = input.agent { agentPress(s, r); return }
    if input.question == nil, let a = input.person {
      switch s {
      case .up: personMove(-1); return
      case .down: personMove(1); return
      case .shiftEnter: if a.focus == .field { type("\n") }; return
      // Na ekranie osoby `⇥` przechodzi do ekranu jej agenta (nie mieści się w linii, jak `↑↓`).
      case .tab where a.kind == .person: openPerson(a.peerId, kind: .agent); return
      // `⇥ answer to` działa także przy pokazanym podglądzie (nie stoi wtedy w linii) i kasuje go.
      case .tab where a.kind == .agent: perform(.cycleReturn); return
      default: break
      }
      // `esc` najpierw zdejmuje zdanie stanu (błąd), potem robi to, co stoi w linii.
      if s == .esc, a.sentence != nil, !a.sending, !a.previewing, a.canceling == nil {
        dropRetry()
        setA { $0.sentence = nil; $0.retry = false; $0.again = false }
        return
      }
      if let k = model.keys.first(where: { $0.stroke == s }) { perform(k.action) }
      return
    }
    if let q = input.question {
      if s == .shiftEnter { type("\n"); return }
      // `esc` najpierw zdejmuje zdanie stanu (błąd), potem robi to, co stoi w linii.
      if s == .esc, q.sentence != nil, !q.saving {
        dropRetry()
        setQ { $0.sentence = nil; $0.retry = false }
        return
      }
      if let k = model.keys.first(where: { $0.stroke == s }) { perform(k.action) }
      return
    }
    switch s {
    case .up: move(-1); return
    case .down: move(1); return
    default: break
    }
    let m = model
    if let k = m.keys.first(where: { $0.stroke == s }) { perform(k.action); return }
    if s == .esc, input.refusal != nil { dropRetry(); set { $0.refusal = nil } }
  }

  /// Zapomina wywołanie do powtórzenia (każdy nowy gest i każda zmiana fokusu).
  private func dropRetry() {
    retryCall = nil
    set { $0.retry = false; $0.retryFocus = nil; $0.person?.retry = false }
  }

  /// Znaki wpisywane w pole `add a Mac`, `add a person` albo w nazwę nowej osoby (także wklejenie).
  public func type(_ text: String) {
    if input.agent != nil { typeAgent(text); return }
    if let q = input.question {
      typeQuestion(text, q)
      return
    }
    if input.person != nil {
      typeAsk(text)
      return
    }
    let clean = MultiplayerPane.clean(text.filter { !$0.isNewline })
    switch input.focus {
    case .field: set { $0.field = String(($0.field + clean).prefix(120)); $0.refusal = nil }
    case .personField: set { $0.personField = String(($0.personField + clean).prefix(120)); $0.refusal = nil }
    case .personName: set { $0.personName = String(($0.personName + clean).prefix(MultiplayerPane.personNameMax)); $0.refusal = nil }
    default: break
    }
  }

  public func backspace() {
    if let r = input.agent {
      guard r.step == .reason || r.step == .ownerReply, !r.saving, !r.reason.isEmpty else { return }
      dropRetry()
      setR { $0.reason.removeLast(); $0.sentence = nil; $0.retry = false }
      return
    }
    if input.question == nil, let a = input.person {
      guard a.focus == .field, !a.text.isEmpty, canEdit(a) else { return }
      dropRetry()
      setA { $0.text.removeLast(); $0.preview = nil; $0.sentence = nil; $0.retry = false; $0.again = false }
      return
    }
    if let q = input.question {
      guard !q.saving, q.card?.isOpen == true else { return }
      dropRetry()
      if q.step == .answer, draftCovers(q) {
        if draftEditing, let d = answerDrafts[q.id], d.phase == .ready, !d.text.isEmpty { d.text.removeLast() }
        return
      }
      switch q.step {
      case .answer where !q.answer.isEmpty: setQ { $0.answer.removeLast(); $0.sentence = nil; $0.retry = false }
      case .reason where !q.reason.isEmpty: setQ { $0.reason.removeLast(); $0.sentence = nil; $0.retry = false }
      default: break
      }
      return
    }
    switch input.focus {
    case .field where !input.field.isEmpty: set { $0.field.removeLast(); $0.refusal = nil }
    case .personField where !input.personField.isEmpty:
      set {
        $0.personField.removeLast(); $0.refusal = nil
        if MultiplayerPane.normalizeAddress($0.personField) == nil { $0.personName = "" }
      }
    case .personName where !input.personName.isEmpty: set { $0.personName.removeLast(); $0.refusal = nil }
    default: break
    }
  }

  public func focus(_ f: MPFocus) {
    if input.agent != nil { agentFocus(f); return }
    if input.question == nil, input.person != nil {
      if model.focusOrder.contains(f) { personFocus(f) }
      return
    }
    guard MultiplayerPane.focusOrder(input).contains(f) else { return }
    dropRetry()
    set { $0.focus = f; $0.roleArmed = nil; $0.ownControlArmed = false; $0.refusal = nil }
    armedKeyId = nil
  }

  private func move(_ d: Int) {
    if input.question == nil, input.person != nil { personMove(d); return }
    let order = MultiplayerPane.focusOrder(input)
    guard let i = order.firstIndex(of: input.focus) else { focus(.title); return }
    focus(order[max(0, min(order.count - 1, i + d))])
  }

  // MARK: akcje

  public func perform(_ a: MPAction) { perform(a, afterRead: false) }

  /// Ekran od osoby, na którym stał gest: cel (pytanie, prośba do agenta, osoba) z krokiem, wyborem i treścią, które
  /// gest by wysłał. Pola odświeżane przez usługę (karta, kolejka, zdanie) nie wchodzą.
  struct HeldScreen: Equatable {
    var kind: String
    var id: String
    var step: String
    var content: [String]
  }

  /// Gest na ekranie od osoby czekający na świeży odczyt pęku, przypięty do ekranu, na którym go zrobiono (jeden
  /// naraz). Po wyniku odczytu wykonuje się tylko wtedy, gdy ten sam ekran nadal stoi; każda zmiana ekranu go zdejmuje.
  private var held: (action: MPAction, screen: HeldScreen)?

  /// Gest odłożony do wyniku odczytu pęku (dla testów).
  var heldGesture: MPAction? { held?.action }

  func heldScreen() -> HeldScreen? {
    if let r = input.agent {
      return HeldScreen(kind: "agent", id: r.id, step: String(describing: r.step),
                        content: [String(describing: r.focus), r.project ?? "", String(r.write), r.pickFocus ?? "",
                                  String(r.accessWrite), r.reason, r.armKey])
    }
    if let q = input.question {
      return HeldScreen(kind: "question", id: q.id, step: String(describing: q.step), content: [q.answer, q.reason])
    }
    if let a = input.person {
      return HeldScreen(kind: "person:\(a.kind)", id: a.peerId, step: String(describing: a.focus),
                        content: [a.text, a.returnTo ?? "", String(a.preview != nil), String(a.previewAt)])
    }
    return nil
  }
  /// `readByGesture` w toku na tym stosie (wynik bez kolejki przychodzi, zanim wywołanie wróci).
  private var gestureReading = false

  private func perform(_ a: MPAction, afterRead: Bool) {
    // Nowy gest zastępuje wywołanie do powtórzenia; `retry` powtarza tylko to, co stoi przy zdaniu na tym wierszu.
    switch a {
    case .retry, .move: break
    default: dropRetry()
    }
    // Gest na ekranie od osoby najpierw czyta sejf: Multiplayer wyłączony poza panelem zdejmuje ekran, zanim cokolwiek
    // (zgoda, odpowiedź, odmowa) pójdzie do usługi.
    if input.agent != nil || input.question != nil || input.person != nil, !afterRead {
      // Odczyt pęku w toku: nic nie idzie do usługi, dopóki stan nie jest znany (ekran zostaje). Inny gest niż
      // odłożony (albo ten sam na zmienionym ekranie) zdejmuje odłożony: wykonuje się tylko ostatni zamiar człowieka.
      if controller.awaitingKeychain {
        if let h = held, h.action != a || h.screen != heldScreen() { held = nil }
        return
      }
      // Świeży odczyt w tle; gest dokończy się po jego wyniku (`keychainChanged`), a przy wyniku od razu (bez
      // kolejki w kontrolerze) już tutaj.
      held = heldScreen().map { (a, $0) }
      gestureReading = true
      controller.readByGesture()
      gestureReading = false
      if controller.awaitingKeychain { return }
      held = nil
      readVault()
      if !MultiplayerPane.isOn(input) { dropScreensFromPeople(); return }
    }
    if afterRead {
      readVault()
      if !MultiplayerPane.isOn(input) { dropScreensFromPeople(); return }
    }
    // Okno pęku czeka na odpowiedź: gest piszący w pęku zatrzymałby wątek główny na tym samym wpisie.
    if controller.awaitingKeychain, Self.needsKeychain(a) { return }
    // Ekran prośby do agenta: jego linia klawiszy ma wyłącznie akcje tego ekranu.
    if input.agent != nil { performAgent(a); return }
    if Self.isGesture(a) { gesture() }
    switch a {
    case .turnOn:
      let wasEmpty = input.vault == .empty
      let e = controller.enableFromPanel()
      set { $0.saveFailed = e == .saveFailed; $0.newKey = wasEmpty && e == nil }
      readVault()
      if e == nil {
        set { $0.focus = .title }
        poll()
      }
    case .turnOff:
      _ = controller.disableFromPanel()
      set { $0.status = nil; $0.peers = []; $0.focus = .title; $0.newKey = false; $0.awaitingOff = true; $0.resetArmed = false }
      readVault()
      poll()
    case .copyCommand:
      copy(input.command)
    case .copyAddress:
      guard let a = MultiplayerPane.carried(input.status?.selfAddress) else { return }
      copy(a)
      flash("address copied · \(a.count) characters")
    case .checkAgain:
      controller.readByGesture()
      readVault()
      poll()
    case .tryAgain:
      controller.tryAgain()
      set { $0.saveFailed = false; $0.refusal = nil }
      readVault()
      poll()
    case .armReset:
      set { $0.resetArmed = true }
    case .confirmReset:
      guard input.resetArmed else { return }
      let e = controller.resetKeyFromPanel()
      set { $0.resetArmed = false; $0.saveFailed = e == .saveFailed; $0.newKey = e == nil; $0.focus = .title }
      readVault()
      poll()
    case .retry where input.question == nil && input.person != nil:
      guard let call = retryCall, input.person?.retry == true else { return }
      dropRetry()
      setA { $0.sentence = nil }
      call()
    case .retry where input.question != nil:
      guard let call = retryCall, input.question?.retry == true else { return }
      dropRetry()
      setQ { $0.sentence = nil; $0.retry = false }
      call()
    case .retry:
      guard let call = retryCall, MultiplayerPane.retryShown(input) else { return }
      dropRetry()
      set { $0.refusal = nil }
      call()
    case .cancel:
      set { $0.resetArmed = false; $0.roleArmed = nil; $0.ownControlArmed = false; $0.refusal = nil }
      armedKeyId = nil
    case .invite:
      invite()
    case let .cancelInvite(id):
      if oneClick { lower(peer: id) { c, done in c.remove(peerId: id, done) }; return }
      let detail = isPersonRow(id) ? "\(name(id)) is no longer asked to pair." : "It stops asking that Mac to pair."
      ask("Cancel the invite to \(name(id))?", detail, "Cancel Invite") { [weak self] in
        self?.lower(peer: id) { c, done in c.remove(peerId: id, done) }
      }
    case let .accept(id):
      // `keyId` = klucz, którego kod pokazano w tym wierszu (usługa odmawia `key-mismatch`, gdy zmienił się w trakcie).
      // Zaproszenia od osoby przy wyłączonym przyjmowaniu lista nie pokazuje, więc nie ma czego przyjąć.
      guard let p = peer(id), p.state == "invited-in", !MultiplayerPane.isHeld(p, input), let k = p.keyId else { return }
      lower(peer: id) { c, done in c.accept(peerId: id, keyId: k, done) } then: { [weak self] r in self?.noteDelivery(r, peer: id) }
    case let .decline(id):
      let person = isPersonRow(id)
      lower(peer: id) { c, done in c.decline(peerId: id, done) } then: { [weak self] r in
        if person, case .ok = r { self?.flash("invite declined · nothing was shared") }
      }
    case let .armRole(id):
      guard let p = peer(id), p.state == "active", let k = p.keyId else { return }
      if oneClick {
        // Jedno kliknięcie na stronie: rola idzie od razu, dokładnie z kluczem tej pary.
        client.grantOwn(peerId: id, keyId: k) { [weak self] r in self?.after(r, peer: id) }
        return
      }
      armedKeyId = k
      set { $0.roleArmed = id; $0.refusal = nil }
    case let .grantRole(id):
      guard input.roleArmed == id, let k = armedKeyId else { return }
      armedKeyId = nil
      client.grantOwn(peerId: id, keyId: k) { [weak self] r in
        self?.set { $0.roleArmed = nil }
        self?.after(r, peer: id)
      }
    case let .dropRole(id):
      localDrops.insert(id)
      lower(peer: id) { c, done in c.dropOwn(peerId: id, done) }
    case let .giveUp(id):
      lower(peer: id) { c, done in c.revokeOwn(peerId: id, done) }
    case .armOwnControl:
      guard input.status?.ownControl == false else { return }
      if oneClick {
        client.setOwnControl(true) { [weak self] r in self?.after(r, peer: nil) }
        return
      }
      set { $0.ownControlArmed = true; $0.refusal = nil }
    case let .ownControl(on):
      // Włączenie tylko po pokazaniu skutku (`armOwnControl`); samo zdarzenie bez uzbrojenia nic nie robi.
      if on {
        guard input.ownControlArmed, input.status?.ownControl == false else { return }
        set { $0.ownControlArmed = false }
        client.setOwnControl(true) { [weak self] r in self?.after(r, peer: nil) }
      } else { lower(peer: nil) { c, done in c.setOwnControl(false, done) } }
    case let .confirmKey(id):
      // Tylko klucz, którego słowa wiersz pokazał; po zmianie kandydata najpierw ponowne porównanie.
      guard let p = peer(id), p.state == "key-changed", let k = p.candidateKeyId, shownCandidate[id] == k else { return }
      if candidateMoved.contains(id) {
        candidateMoved.remove(id)
        candidateQuietUntil[id] = now().addingTimeInterval(Self.candidateQuiet)
        flash(Self.candidateMovedText)
        return
      }
      if let until = candidateQuietUntil[id], now() < until {
        flash(Self.candidateMovedText)
        return
      }
      candidateQuietUntil[id] = nil
      let ts = tailscaleLogin?(p)
      lower(peer: id) { c, done in c.confirmKey(peerId: id, keyId: k, tsLogin: ts, done) }
    case let .confirmPair(id):
      guard let p = peer(id), p.state == "unconfirmed", let k = p.keyId else { return }
      let ts = tailscaleLogin?(p)
      lower(peer: id) { c, done in c.confirmPair(peerId: id, keyId: k, tsLogin: ts, done) }
    case let .remove(id):
      if oneClick { lower(peer: id) { c, done in c.remove(peerId: id, done) }; return }
      let n = name(id)
      let (title, detail) = isPersonRow(id)
        ? ("Remove \(n)?", "\(n)’s questions stop reaching this Mac and yours stop reaching \(n). To talk again you pair and compare the codes again.")
        : ("Remove \(n) from your Macs?", "Its role here goes too. To pair again, both Macs compare the whole code.")
      ask(title, detail, "Remove") { [weak self] in
        self?.lower(peer: id) { c, done in c.remove(peerId: id, done) }
      }
    case let .move(d):
      move(d)
    case .invitePerson:
      invitePerson()
    case .editName:
      guard MultiplayerPane.normalizeAddress(input.personField) != nil else { return }
      set { $0.focus = .personName; $0.refusal = nil }
    case .editAddress:
      set { $0.focus = .personField; $0.refusal = nil }
    case let .pause(id):
      guard let p = peer(id), p.state == "active" else { return }
      lower(peer: id) { c, done in c.pause(peerId: id, done) }
    case let .resume(id):
      guard let p = peer(id), p.state == "paused" else { return }
      lower(peer: id) { c, done in c.resume(peerId: id, done) }
    case let .acceptRequests(on):
      lower(peer: nil) { c, done in c.setAcceptRequests(on, done) }
    case let .openQuestion(id):
      openQuestion(id)
    case .copyAnswer where input.question == nil && input.person != nil:
      copyAskedAnswer()
    case .sendAnswer, .sendAsShown, .armDecline, .sendDecline, .back, .later, .copyAnswer, .copyText:
      performQuestion(a)
    case let .ask(id):
      openPerson(id)
    case .leavePerson:
      leavePerson()
    case .previewQuestion:
      previewQuestion()
    case .sendQuestion:
      sendQuestion(asShown: false)
    case .sendQuestionAsShown:
      sendQuestion(asShown: true)
    case .editQuestion:
      guard let p = input.person, canEdit(p) else { return }
      setA { $0.preview = nil; $0.sentence = nil; $0.retry = false; $0.again = false; $0.focus = .field }
    case let .cancelQuestion(id):
      cancelQuestion(id)
    case let .askAgain(id):
      askAgain(id)
    case let .askAgent(id):
      openPerson(id, kind: .agent)
    case .cycleReturn:
      cycleReturn()
    case .allowAgent, .openProject, .openAccess, .chooseProject, .keepReadOnly, .allowChanges, .stopWork,
         .allowSuperagent, .alwaysAllowSuperagent, .startAgent, .armOwnerReply, .sendOwnerReply, .sendHeldAnswer:
      break
    case let .reconnect(id):
      // Jedno kliknięcie, bez kodów i bez okna: para nadpisana w miejscu, potem świeży odczyt osób (`after` → `poll`).
      guard let p = peer(id), p.reconnectable, !fixing.contains(id) else { return }
      fixing.insert(id)
      let n = name(id)
      lower(peer: id) { c, done in c.reconnect(peerId: id, done) } then: { [weak self] r in
        self?.fixing.remove(id)
        if let t = MPPairFixCopy.reconnected(r, name: n) { self?.flash(t) }
      }
    case let .askUpdate(id):
      // Zwykłe pytanie ze stałym zdaniem (podgląd i wysyłka tymi samymi trasami); usługa zdejmuje znacznik dla starszych.
      guard let p = peer(id), p.state == "active", !fixing.contains(id) else { return }
      fixing.insert(id)
      let n = name(id)
      client.askUpdate(peerId: id) { [weak self] r in
        guard let self else { return }
        self.fixing.remove(id)
        self.after(r, peer: id)
        if case .ok = r { self.flash(MPPairFixCopy.askedUpdate(n)) }
      }
    }
  }

  /// Reconnect albo prośba o aktualizację w drodze (pary): drugi klik nic nie robi.
  private var fixing: Set<String> = []

  /// Gesty, które kończą cichy start: włączenie, zaproszenie i przyjęcie albo potwierdzenie pary.
  static func isGesture(_ a: MPAction) -> Bool {
    switch a {
    case .turnOn, .invite, .invitePerson, .accept, .confirmPair, .confirmKey: return true
    default: return false
    }
  }

  private func isPersonRow(_ id: String) -> Bool { peer(id).map { MultiplayerPane.isPerson($0, intents: input.intents) } ?? false }

  /// Zaproszenie z pola `add a person`: nazwa wpisana po `⇥` albo pierwszy człon adresu; zamiar „osoba” zapamiętany.
  private func invitePerson() {
    guard let address = MultiplayerPane.normalizeAddress(input.personField) else { return }
    let display = MultiplayerPane.personName(input, address: address)
    lower(peer: nil) { c, done in c.invite(address: address, displayName: display, done) } then: { [weak self] r in
      guard let self, case let .ok(d) = r else { return }
      self.remember(intent: "person", d)
      self.noteDelivery(r, peer: nil)
      self.set { $0.personField = ""; $0.personName = ""; if $0.focus == .personName { $0.focus = .personField } }
    }
  }

  /// Zamiar zaproszenia (Mac albo osoba) z `peer.peerId` w odpowiedzi `peers/invite`.
  private func remember(intent: String, _ d: Data) {
    guard let id = MultiplayerPairOutcome.decode(d)?.peer?.peerId else { return }
    freshIntents.insert(id)
    var all = input.intents
    all[id] = intent
    memory?.set(all, forKey: MultiplayerPeopleLook.intentKey)
    set { $0.intents = all }
  }

  /// `delivered:false` w odpowiedzi zaproszenia albo przyjęcia: wiersz mówi, że tamten Mac jeszcze nie wie.
  private func noteDelivery(_ r: MultiplayerCallResult, peer id: String?) {
    guard case let .ok(d) = r, let o = MultiplayerPairOutcome.decode(d), let pid = o.peer?.peerId ?? id else { return }
    if o.delivered == false {
      undeliveredAt[pid] = o.peer?.state ?? peer(pid)?.state
      let hint = o.hint ?? "unreachable"
      set { $0.undelivered[pid] = hint }
    } else {
      undeliveredAt[pid] = nil
      set { $0.undelivered[pid] = nil }
    }
  }

  /// Jedno przygaszone zdanie w miejscu linii klawiszy, gaśnie samo po 4 s.
  private func flash(_ text: String) {
    flashSeq += 1
    let seq = flashSeq
    set { $0.refusal = text; $0.refusalTone = .dim }
    later(4) { [weak self] in
      guard let self, self.flashSeq == seq, self.input.refusal == text else { return }
      self.set { $0.refusal = nil }
    }
  }

  /// Etap 5: „Invite” przy Macu z listy tej samej sieci (klik człowieka na stronie). `tsLogin` = konto z `tailscale
  /// status` (tylko przy fladze tożsamości): usługa dowodzi klucza pod adresem i odpowiedź „Connect” tamtej strony robi
  /// parę aktywną bez kodu. Gdy usługa tożsamości nie potwierdzi (409 `identity-unconfirmed`: starsza wersja, brak
  /// dowodu), to samo kliknięcie idzie raz jako zwykłe zaproszenie (porównanie kodu, jak dotąd).
  public func inviteNearby(_ m: MPNearbyMac, tsLogin: String?) {
    guard MultiplayerPane.isOn(input) else { return }
    gesture()
    let name = m.own ? m.macName : m.ownerName
    let plain: () -> Void = { [weak self] in
      self?.lower(peer: nil) { c, done in c.invite(address: m.address, displayName: name, done) } then: { [weak self] r in
        if case let .ok(d) = r { self?.remember(intent: m.own ? "mac" : "person", d) }
      }
    }
    guard let tsLogin else { plain(); return }
    client.invite(address: m.address, displayName: name, tsLogin: tsLogin) { [weak self] r in
      guard let self else { return }
      if case .refused(409, "identity-unconfirmed") = r { plain(); return }
      if case let .ok(d) = r { self.remember(intent: m.own ? "mac" : "person", d) }
      self.after(r, peer: nil)
    }
  }

  /// Etap 5: przełącznik „Let this Mac send prompts here” przy własnym Macu na stronie — jeden gest, bez uzbrajania.
  /// Włączenie nadaje rolę temu Macowi (z kluczem tej pary) i, gdy prompty z własnych Maków są wyłączone, w tym samym
  /// geście włącza `ownControl`; role zachowane wtedy na innych Makach (na stronie stoją jako wyłączone) zdejmuje, żeby
  /// włączył się dokładnie ten jeden Mac. Wyłączenie zdejmuje rolę tylko temu Macowi.
  public func macPrompts(_ id: String, on: Bool) {
    guard MultiplayerPane.isOn(input), let p = peer(id), p.state == "active", p.sameLogin else { return }
    gesture()
    guard on else {
      if p.role == "own" { perform(.dropRole(id)) }
      return
    }
    if input.status?.ownControl != true {
      for o in input.peers where o.peerId != id && o.role == "own" { perform(.dropRole(o.peerId)) }
      client.setOwnControl(true) { [weak self] r in self?.after(r, peer: nil) }
    }
    if p.role != "own", let k = p.keyId {
      client.grantOwn(peerId: id, keyId: k) { [weak self] r in self?.after(r, peer: id) }
    }
  }

  private func invite() {
    guard let address = MultiplayerPane.normalizeAddress(input.field) else { return }
    lower(peer: nil) { c, done in c.invite(address: address, displayName: MultiplayerPane.suggestedName(address), done) } then: { [weak self] r in
      guard let self, case let .ok(d) = r else { return }
      self.remember(intent: "mac", d)
      self.set { $0.field = "" }
    }
  }

  /// Zmiana pary albo wyłącznika: wynik `not-saved` zapamiętuje to samo wywołanie dla `retry` razem z wierszem, na
  /// którym padło (fokus w chwili gestu); sukces (i `then`) dopiero po 200. Nazwa z czasów, gdy przechodziły tędy tylko
  /// obniżenia zaufania; podniesienie idzie tą samą drogą, bo usługa też potwierdza je dopiero po zapisie, ale jego
  /// `retry` znika ze zmianą fokusu, więc zaufanie rośnie tylko na wierszu, na którym widać kody.
  private func lower(peer id: String?, _ call: @escaping (MultiplayerClient, @escaping (MultiplayerCallResult) -> Void) -> Void,
                     then: ((MultiplayerCallResult) -> Void)? = nil) {
    let target = input.focus
    call(client) { [weak self] r in
      guard let self else { return }
      if case .refused(503, "not-saved") = r {
        self.retryCall = { [weak self] in self?.lower(peer: id, call, then: then) }
        self.set { $0.retry = true; $0.retryFocus = target }
      } else {
        self.dropRetry()
      }
      self.after(r, peer: id)
      then?(r)
    }
  }

  private func ask(_ title: String, _ detail: String, _ button: String, _ then: @escaping () -> Void) {
    confirm(title, detail, button) { ok in if ok { then() } }
  }

  private func after(_ r: MultiplayerCallResult, peer id: String?) {
    switch r {
    case .ok:
      set { $0.refusal = nil }
    case let .refused(status, code):
      log("mp.panel refused status=\(status) code=\(code ?? "-")")
      let person = id.map(isPersonRow) ?? [.personField, .personName, .peopleSwitch].contains(input.focus)
      let t = MultiplayerPane.refusalText(status: status, code: code, name: id.map(name) ?? "that Mac", person: person)
      set { $0.refusal = t?.0; $0.refusalTone = t?.1 ?? .amber }
    case .failed:
      let t = MultiplayerPane.refusalText(status: nil, code: nil)
      set { $0.refusal = t?.0; $0.refusalTone = t?.1 ?? .amber }
    }
    poll()
  }

  private func peer(_ id: String) -> MultiplayerPeer? { input.peers.first { $0.peerId == id } }
  private func name(_ id: String) -> String { peer(id).map { MultiplayerPane.clean($0.displayName) } ?? "that Mac" }

  // MARK: pytanie od osoby

  /// Otwiera ekran pytania (z wiersza osoby, ze znaku w pasie albo z powiadomienia); niewysłany tekst wraca.
  /// Tylko przy statusie odczytanym w tym oknie z włączonym przyjmowaniem. Status jeszcze nieznany (np. klik w stare
  /// powiadomienie tuż po otwarciu okna): pytanie czeka na odczyt statusu i nic od osoby nie jest czytane ani widać.
  public func openQuestion(_ id: String) {
    held = nil
    guard let s = input.status else {
      pendingQuestion = id
      return
    }
    pendingQuestion = nil
    guard Self.accepting(s) else { return }
    show(id)
    refreshCard()
  }

  /// Ekran pytania bez karty (karta przychodzi z `readCard`); prośba do agenta, gdy skrzynka zna już jej rodzaj
  /// (inaczej rodzaj rozstrzyga karta).
  private func show(_ id: String) {
    dropRetry()
    held = nil
    if let a = input.person {
      if !a.text.isEmpty, !a.sending { askDrafts[a.peerId] = a.text }
      set { $0.person = nil }
    }
    if let q = input.question, q.id != id, !q.answer.isEmpty { drafts[q.id] = q.answer }
    if input.question?.id != id { shieldOpen = false; draftEditing = false }
    if input.inbox.first(where: { $0.id == id })?.kind == "ask-agent" {
      set { $0.question = nil; $0.agent = MPAgentRequestState(id: id); $0.refusal = nil; $0.now = nowMs }
      placeInQueue()
      return
    }
    var q = MPQuestionState(id: id)
    q.answer = drafts[id] ?? ""
    set { $0.question = q; $0.agent = nil; $0.refusal = nil; $0.now = nowMs }
    placeInQueue()
  }

  /// Pytanie albo prośba do agenta otwarte na ekranie (dla powiadomień: nie ma po co powiadamiać o tym, co człowiek
  /// właśnie czyta).
  public var openQuestionId: String? { input.question?.id ?? input.agent?.id }

  /// Pozycja pytania wśród czekających pytań tej samej osoby (w kolejności doręczenia).
  private func placeInQueue() {
    if let r = input.agent {
      let peer = r.card?.peerId ?? input.inbox.first { $0.id == r.id }?.peerId
      let open = input.inbox.filter { $0.peerId != nil && $0.peerId == peer && $0.isOpenAgentRequest }.sorted { $0.deliveredAt < $1.deliveredAt }
      let idx = open.firstIndex { $0.id == r.id }
      setR {
        $0.count = max(1, open.count + (idx == nil && r.card?.isOpen != false ? 1 : 0))
        $0.position = min((idx ?? open.count) + 1, $0.count)
      }
      return
    }
    guard let q = input.question else { return }
    let peer = q.card?.peerId ?? input.inbox.first { $0.id == q.id }?.peerId
    let open = input.inbox.filter { $0.peerId != nil && $0.peerId == peer && $0.isOpenQuestion }.sorted { $0.deliveredAt < $1.deliveredAt }
    let idx = open.firstIndex { $0.id == q.id }
    setQ {
      $0.count = max(1, open.count + (idx == nil && q.card?.isOpen != false ? 1 : 0))
      $0.position = (idx ?? open.count) + 1
      if $0.position > $0.count { $0.position = $0.count }
    }
  }

  /// Karta od nowa w łańcuchu: najpierw `GET status`, karta tylko przy włączonym przyjmowaniu.
  private func refreshCard() {
    if let id = input.agent?.id { refreshAgentCard(id); return }
    guard let id = input.question?.id else { return }
    client.status { [weak self] r in
      guard let self, self.input.question?.id == id, case let .success(s) = r else { return }
      self.applyStatus(s)
      guard Self.accepting(s), self.input.question?.id == id else { return }
      self.readCard(id)
    }
  }

  /// `GET inbox/{id}` i jedno `seen`; karta i `seen` tylko, gdy ostatni odczyt statusu ma przyjmowanie włączone.
  private func readCard(_ id: String) {
    client.inboxCard(id: id) { [weak self] r in
      guard let self, self.input.question?.id == id, let s = self.input.status, Self.accepting(s) else { return }
      switch r {
      case let .success(c) where c.kind == "ask-agent":
        // Rodzaj rozstrzyga karta: prośba do agenta ma własny ekran (pole odpowiedzi nigdy jej nie dotyczy).
        self.set { $0.question = nil; $0.agent = MPAgentRequestState(id: id); $0.now = self.nowMs }
        self.readAgentCard(id)
      case let .success(c):
        let t = self.nowMs
        // Karta zamknięta niesie wynik; zdanie o geście sprzed odczytu (np. brak odpowiedzi usługi) już nie obowiązuje.
        if !c.isOpen, self.input.question?.sentence != nil { self.dropRetry() }
        if !c.isOpen { self.forgetAnswerDraft(id) }
        self.setQ {
          $0.card = c; $0.cardAt = t
          if !c.isOpen { $0.sentence = nil; $0.retry = false }
        }
        self.set { $0.now = t }
        self.placeInQueue()
        if c.isOpen, c.seenAt == nil, !self.seenSent.contains(id) {
          self.seenSent.insert(id)
          self.client.seen(id: id) { [weak self] r in
            if case let .refused(st, code) = r { self?.log("mp.question seen refused status=\(st) code=\(code ?? "-")") }
          }
        }
      case let .failure(.refused(st, code)):
        self.log("mp.question card refused status=\(st) code=\(code ?? "-")")
        let t = MultiplayerQuestionPane.refusalText(status: st, code: code, name: self.questionName)
        self.setQ { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber; $0.retry = false }
      case .failure:
        break
      }
    }
  }

  private var questionName: String { MultiplayerPane.clean(input.question?.card?.from.displayName ?? "") }

  private func typeQuestion(_ text: String, _ q: MPQuestionState) {
    guard !q.saving, q.card?.isOpen == true, MultiplayerQuestionPane.outcome(q, now: input.now) == nil else { return }
    dropRetry()
    if q.step == .answer, draftCovers(q) {
      // Szkic na karcie: pisanie poprawia go wyłącznie po kliknięciu w tekst (pole odpowiedzi jest wtedy ukryte).
      guard draftEditing, let d = answerDrafts[q.id], d.phase == .ready else { return }
      let clean = MultiplayerQuestionPane.cleanMultiline(text.replacingOccurrences(of: "\r\n", with: "\n"))
      d.text = String((d.text + clean).prefix(MultiplayerQuestionPane.answerMax + 1_000))
      return
    }
    switch q.step {
    case .answer:
      // Wpisany tekst jest tekstem człowieka; znaki sterujące poza łamaniem wiersza i tabulatorem odpadają.
      let clean = MultiplayerQuestionPane.cleanMultiline(text.replacingOccurrences(of: "\r\n", with: "\n"))
      setQ {
        $0.answer = String(($0.answer + clean).prefix(MultiplayerQuestionPane.answerMax + 1_000))
        $0.sentence = nil; $0.retry = false
      }
    case .reason:
      let clean = MultiplayerPane.clean(text.filter { !$0.isNewline })
      setQ { $0.reason = String(($0.reason + clean).prefix(MultiplayerQuestionPane.reasonMax)); $0.sentence = nil; $0.retry = false }
    case .reconfirm:
      break
    }
  }

  private func performQuestion(_ a: MPAction) {
    guard let q = input.question else { return }
    let open = q.card?.isOpen == true && MultiplayerQuestionPane.outcome(q, now: input.now) == nil
    switch a {
    case .later:
      if open, !q.answer.isEmpty { drafts[q.id] = q.answer } else if !open { drafts[q.id] = nil }
      let peer = q.card?.peerId
      set {
        $0.question = nil
        if let peer, MultiplayerPane.focusOrder($0).contains(.person(peer)) { $0.focus = .person(peer) }
      }
      poll()
    case .back:
      setQ { $0.step = .answer; $0.sentence = nil; $0.retry = false; $0.draftText = nil }
    case .armDecline:
      guard open, !q.saving else { return }
      setQ { $0.step = .reason; $0.sentence = nil; $0.retry = false }
    case .copyAnswer:
      if let t = q.card?.answer?.text { copy(t) }
    case .copyText:
      if !q.answer.isEmpty { copy(q.answer) }
    case .sendDecline:
      guard open, !q.saving, q.step == .reason else { return }
      sendDecline(q.id, q.reason)
    case .sendAnswer:
      guard open, !q.saving, q.step == .answer, let c = q.card, !draftCovers(q),
            !q.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            q.answer.count <= MultiplayerQuestionPane.answerMax else { return }
      sendAnswer(q.id, hash: c.contentHash, text: q.answer, confirm: nil, masked: nil)
    case .sendAsShown:
      // Drugi gest liczy się dopiero po przerwie od pokazania tekstu po maskowaniu (ten sam akord i to samo miejsce
      // przycisku co `send`: podwójne `⌘↵` albo podwójny klik nie może wysłać zmienionego tekstu).
      guard open, !q.saving, case let .reconfirm(masked, _, confirm) = q.step, let c = q.card,
            nowMs - q.reconfirmAt >= MultiplayerQuestionPane.reconfirmPauseMs else { return }
      sendAnswer(q.id, hash: c.contentHash, text: q.draftText ?? q.answer, confirm: confirm, masked: masked)
    default:
      break
    }
  }

  /// Odpowiedź: sukces dopiero po 200; 409 `reconfirm-required` pokazuje tekst po maskowaniu i czeka na drugą zgodę.
  private func sendAnswer(_ id: String, hash: String, text: String, confirm: String?, masked: String?) {
    setQ { $0.saving = true; $0.sentence = nil; $0.retry = false }
    client.answer(id: id, contentHash: hash, text: text, confirm: confirm) { [weak self] r, body in
      guard let self, self.input.question?.id == id else { return }
      self.setQ { $0.saving = false }
      switch r {
      case .ok:
        let t = self.nowMs
        self.drafts[id] = nil
        // Usługa zapomniała szkic razem z odpowiedzią; model też.
        self.answerDrafts[id]?.sent()
        self.answerDrafts[id] = nil
        self.draftEditing = false
        self.setQ {
          $0.card?.state = "answered"
          $0.card?.answer = MultiplayerInboxCard.Answer(text: masked ?? text, truncated: false, masked: masked == nil ? 0 : 1)
          $0.card?.decidedAt = t
          $0.step = .answer
        }
        self.decided(id)
      case .refused(409, "reconfirm-required"):
        guard let rc = MultiplayerReconfirm.decode(body) else {
          self.setQ { $0.sentence = "the service answered oddly · nothing was sent"; $0.sentenceTone = .amber }
          return
        }
        let t = self.nowMs
        self.setQ {
          $0.step = .reconfirm(masked: MultiplayerQuestionPane.cleanMultiline(rc.masked.text), hits: rc.masked.hits, confirm: rc.confirm)
          $0.reconfirmAt = t
        }
      default:
        self.refusedQuestion(r) { [weak self] in self?.sendAnswer(id, hash: hash, text: text, confirm: confirm, masked: masked) }
      }
    }
  }

  private func sendDecline(_ id: String, _ reason: String) {
    let r0 = reason.trimmingCharacters(in: .whitespaces)
    setQ { $0.saving = true; $0.sentence = nil; $0.retry = false }
    client.declineQuestion(id: id, reason: r0) { [weak self] r in
      guard let self, self.input.question?.id == id else { return }
      self.setQ { $0.saving = false }
      if case .ok = r {
        let t = self.nowMs
        self.drafts[id] = nil
        self.answerDrafts[id]?.sent()
        self.answerDrafts[id] = nil
        self.draftEditing = false
        self.setQ { $0.card?.state = "declined"; $0.card?.declineText = r0.isEmpty ? nil : r0; $0.card?.decidedAt = t; $0.step = .answer }
        self.decided(id)
        return
      }
      self.refusedQuestion(r) { [weak self] in self?.sendDecline(id, reason) }
    }
  }

  /// Odmowa usługi na ekranie pytania: jedna linia; 503 `not-saved` daje `retry` z tym samym wywołaniem; karta
  /// czytana od nowa, gdy prośba się zmieniła albo wygasła, i gdy usługa nie odpowiedziała (stan nieznany).
  private func refusedQuestion(_ r: MultiplayerCallResult, retry call: @escaping () -> Void) {
    switch r {
    case .ok: return
    case let .refused(status, code):
      log("mp.question refused status=\(status) code=\(code ?? "-")")
      if code == "expired" || code == "state-changed" { refreshCard(); return }
      let t = MultiplayerQuestionPane.refusalText(status: status, code: code, name: questionName)
      let canRetry = status == 503 && code == "not-saved"
      if canRetry { retryCall = call }
      setQ { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber; $0.retry = canRetry }
      if code == "content-changed" { refreshCard() }
    case .failed:
      let t = MultiplayerQuestionPane.refusalText(status: nil, code: nil, name: questionName)
      setQ { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber; $0.retry = false }
      refreshCard()
    }
  }

  /// Po decyzji: karta od nowa (godzina z usługi), a gdy ta osoba ma dalsze pytania, po 2 s następne.
  private func decided(_ id: String) {
    refreshCard()
    client.inbox { [weak self] r in
      guard let self, case let .success(rows) = r else { return }
      let t = self.nowMs
      self.set { $0.inbox = rows.filter { $0.kind == "ask-person" }; $0.inboxAt = t }
      let peer = self.input.question?.card?.peerId
      guard let next = rows.filter({ $0.peerId != nil && $0.peerId == peer && $0.isOpenQuestion && $0.id != id })
        .min(by: { $0.deliveredAt < $1.deliveredAt }) else { return }
      self.later(2) { [weak self] in
        guard let self, self.input.question?.id == id else { return }
        self.openQuestion(next.id)
      }
    }
  }

  // MARK: pytanie do osoby

  /// Ekran osoby (albo jej agenta) z fokusem w polu; tylko dla pary, do której można teraz pisać. Niewysłany tekst wraca
  /// (osobno dla obu ekranów). Na ekranie agenta `answer goes to` zaczyna od sesji wybranej ostatnio dla tej osoby,
  /// o ile stoi na liście usługi; inaczej `this screen only`. Ten sam ekran (ta sama osoba, ten sam rodzaj), który już
  /// stoi, zostaje bez zmian: tekst, podgląd, sesja powrotu, wysyłka i jej ponowienie nie przepadają, a wołający
  /// z `onChange` (pole People czekające na status) dochodzi do punktu stałego zamiast pętli `openPerson` ↔ `onChange`.
  public func openPerson(_ id: String, kind: MPAskKind = .person, rememberReturn: Bool = true) {
    guard input.question == nil, let s = input.status, Self.accepting(s), MultiplayerPersonPane.askable(peer(id), input) else { return }
    if let old = input.person, old.peerId == id, old.kind == kind { return }
    if let old = input.person {
      guard canEdit(old), old.canceling == nil else { return }
      if old.text.isEmpty { askDrafts[Self.draftKey(old)] = nil } else { askDrafts[Self.draftKey(old)] = old.text }
    }
    dropRetry()
    held = nil
    var a = MPAskState(peerId: id, kind: kind)
    a.text = askDrafts[Self.draftKey(a)] ?? ""
    if kind == .agent, rememberReturn { a.returnTo = returnMemory[id] }
    set { $0.person = a; $0.refusal = nil; $0.now = nowMs }
    readOutbox()
    readSessions()
  }

  /// Klucz niewysłanego tekstu: osobno ekran osoby i ekran jej agenta.
  static func draftKey(_ a: MPAskState) -> String { a.kind == .agent ? "agent:\(a.peerId)" : a.peerId }

  /// Osoba na otwartym ekranie (dla testów i okna).
  public var openPersonId: String? { input.person?.peerId }

  /// Z ekranu osoby do sekcji, fokus na jej wierszu; niewysłany tekst zostaje do zamknięcia okna. W czasie podglądu
  /// albo wysyłki ekran zostaje (wynik musi trafić na ten ekran).
  private func leavePerson() {
    guard let a = input.person, canEdit(a), a.canceling == nil else { return }
    if a.text.isEmpty { askDrafts[Self.draftKey(a)] = nil } else { askDrafts[Self.draftKey(a)] = a.text }
    set {
      $0.person = nil
      if MultiplayerPane.focusOrder($0).contains(.person(a.peerId)) { $0.focus = .person(a.peerId) }
    }
    poll()
  }

  /// Pole i podgląd wolno zmieniać, gdy nic nie jest w drodze.
  private func canEdit(_ a: MPAskState) -> Bool { !a.sending && !a.previewing }

  private func typeAsk(_ text: String) {
    guard let a = input.person, a.focus == .field, canEdit(a), MultiplayerPersonPane.askable(peer(a.peerId), input) else { return }
    dropRetry()
    // Wpisany tekst jest tekstem człowieka; znaki sterujące poza łamaniem wiersza i tabulatorem odpadają.
    let clean = MultiplayerQuestionPane.cleanMultiline(text.replacingOccurrences(of: "\r\n", with: "\n"))
    setA {
      $0.text = String(($0.text + clean).prefix(MultiplayerPersonPane.quoteMax + 1_000))
      $0.preview = nil; $0.sentence = nil; $0.retry = false; $0.again = false
    }
  }

  private func personMove(_ d: Int) {
    let order = model.focusOrder
    guard let a = input.person else { return }
    let now: MPFocus = { if case let .asked(id) = a.focus { return .asked(id) } else { return .askField } }()
    guard let i = order.firstIndex(of: now) else { personFocus(.askField); return }
    personFocus(order[max(0, min(order.count - 1, i + d))])
  }

  private func personFocus(_ f: MPFocus) {
    guard let a = input.person, a.canceling == nil else { return }
    let to: MPAskState.Focus
    switch f {
    case let .asked(id): to = .asked(id)
    default: to = .field
    }
    guard to != a.focus else { return }
    dropRetry()
    setA { $0.focus = to; $0.sentence = nil; $0.retry = false; $0.again = false }
    if case let .asked(id) = to { readItem(id) }
  }

  /// `GET outbox` przy otwartym ekranie osoby: wiersze tej osoby; fokus z wiersza, którego już nie ma, wraca do pola.
  private func readOutbox() {
    guard let id = input.person?.peerId, let kind = input.person?.kind else { return }
    client.outbox { [weak self] r in
      guard let self, self.input.person?.peerId == id, self.input.person?.kind == kind, case let .success(all) = r else { return }
      let rows = MultiplayerPersonPane.rows(all, peer: id, kind: kind)
      let ids = Set(rows.map(\.id))
      self.setA {
        $0.rows = rows
        $0.items = $0.items.filter { ids.contains($0.key) }
        if case let .asked(f) = $0.focus, !ids.contains(f) { $0.focus = .field }
      }
      self.set { $0.now = self.nowMs }
      if case let .asked(f)? = self.input.person?.focus { self.readItem(f) }
    }
  }

  /// Ekran agenta: sesje, do których może wrócić odpowiedź (co odczyt). Sesja, której już nie ma, wypada z wyboru, ale
  /// tylko gdy nic nie jest w drodze; pokazany podgląd zostaje taki, jaki człowiek widział (ekran mówi `previewReturn`,
  /// nie nową listę).
  private func readSessions() {
    guard let a = input.person, a.kind == .agent else { return }
    let id = a.peerId
    client.returnSessions { [weak self] r in
      guard let self, self.input.person?.peerId == id, self.input.person?.kind == .agent, case let .success(list) = r else { return }
      self.setA {
        $0.sessions = list
        if let sid = $0.returnTo, !list.contains(where: { $0.sid == sid }), $0.preview == nil, !$0.previewing, !$0.sending { $0.returnTo = nil }
      }
    }
  }

  /// `⇥ answer to`: następna sesja z listy, na końcu `this screen only`. Kasuje podgląd i jego token (podgląd pieczętuje
  /// sesję); nic nie wysyła.
  private func cycleReturn() {
    guard let a = input.person, a.kind == .agent, a.focus == .field, canEdit(a), a.canceling == nil,
          MultiplayerPersonPane.askable(peer(a.peerId), input) else { return }
    let next = MultiplayerPersonPane.nextReturn(a)
    returnMemory[a.peerId] = next
    memory?.set(returnMemory, forKey: MultiplayerPeopleLook.returnKey)
    setA { $0.returnTo = next; $0.preview = nil; $0.sentence = nil; $0.retry = false; $0.again = false }
  }

  /// Całe pytanie i odpowiedź wiersza z fokusem.
  private func readItem(_ id: String, then: ((MultiplayerOutboxItem) -> Void)? = nil) {
    guard let peer = input.person?.peerId else { return }
    client.outboxItem(id: id) { [weak self] r in
      guard let self, self.input.person?.peerId == peer, case let .success(item) = r else { return }
      self.setA { $0.items[id] = item }
      then?(item)
    }
  }

  /// `↵ preview`: jedno wywołanie na gest; w czasie odczytu następne `↵` nic nie robi.
  private func previewQuestion() {
    guard let a = input.person, a.focus == .field, canEdit(a), a.preview == nil, a.canceling == nil,
          MultiplayerPersonPane.askable(peer(a.peerId), input),
          !a.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          a.text.count <= MultiplayerPersonPane.quoteMax else { return }
    let id = a.peerId, text = a.text, kind = a.kind
    // Sesja odpowiedzi tylko z listy usługi (wybór człowieka); tekst prośby nigdy jej nie wskazuje.
    let back = kind == .agent ? a.returnTo.flatMap { sid in a.sessions?.first { $0.sid == sid } } : nil
    setA { $0.previewing = true; $0.sentence = nil; $0.retry = false; $0.again = false }
    client.previewQuestion(to: id, quote: text, kind: kind, returnTo: back?.sid) { [weak self] r in
      guard let self, self.input.person?.peerId == id, self.input.person?.kind == kind else { return }
      self.setA { $0.previewing = false }
      guard self.input.person?.text == text, self.input.person?.returnTo == a.returnTo else { return }
      switch r {
      case let .ok(d):
        guard let p = MultiplayerQuestionPreview.decode(d) else {
          self.setA { $0.sentence = "the service answered oddly · nothing was sent"; $0.sentenceTone = .amber }
          return
        }
        let t = self.nowMs
        // Podgląd pieczętuje sesję, którą niesie jego token (`back`); ekran mówi ją aż do `esc edit`.
        self.setA { $0.preview = p; $0.previewAt = t; $0.previewReturn = back }
      case let .refused(status, code):
        self.log("mp.ask preview refused status=\(status) code=\(code ?? "-")")
        let s = MultiplayerPersonPane.refusalText(status: status, code: code, name: self.name(id))
        self.setA { $0.sentence = s?.0; $0.sentenceTone = s?.1 ?? .amber }
      case .failed:
        self.setA { $0.sentence = "the service didn’t answer · try again"; $0.sentenceTone = .amber }
      }
    }
  }

  /// `⌘↵ send to <imię>` (bez maski) albo `⌘↵ send as shown` (z maską, po przerwie od jej pokazania).
  private func sendQuestion(asShown: Bool) {
    guard let a = input.person, a.focus == .field, canEdit(a), let p = a.preview, !p.blocked, let token = p.token,
          MultiplayerPersonPane.askable(peer(a.peerId), input) else { return }
    if asShown {
      guard p.hits > 0, let c = p.confirm, nowMs - a.previewAt >= MultiplayerQuestionPane.reconfirmPauseMs else { return }
      postQuestion(a.peerId, kind: a.kind, token: token, confirm: c)
    } else {
      guard p.hits == 0 else { return }
      postQuestion(a.peerId, kind: a.kind, token: token, confirm: nil)
    }
  }

  /// `outbox/send`: zadanie w kolejce dopiero po 200 (usługa zapisała je na dysk).
  private func postQuestion(_ id: String, kind: MPAskKind, token: String, confirm: String?) {
    let draft = Self.draftKey(MPAskState(peerId: id, kind: kind))
    setA { $0.sending = true; $0.sentence = nil; $0.retry = false; $0.again = false }
    client.sendQuestion(previewToken: token, confirm: confirm) { [weak self] r, body in
      guard let self else { return }
      // Zapisane pytanie nie zostaje szkicem, także gdy ekran osoby zniknął w czasie wysyłki.
      if case .ok = r { self.askDrafts[draft] = nil }
      guard self.input.person?.peerId == id, self.input.person?.kind == kind else { return }
      // Zapisane: koniec wysyłki i puste pole w jednej zmianie, więc obserwator (wątek People) widzi wysłaną
      // wiadomość od razu, a nie stan pośredni „nie wysyła, tekst nadal w polu”, nieodróżnialny od odmowy.
      if case .ok = r {} else { self.setA { $0.sending = false } }
      switch r {
      case let .ok(d):
        self.askDrafts[draft] = nil
        let row = MultiplayerDecode.sent(d)
        if let row { self.onSent?(row.id, id) }
        self.setA {
          $0.sending = false
          $0.text = ""; $0.preview = nil; $0.focus = .field
          if let row, row.kind == kind.wire, row.to.peerId == id {
            $0.rows = (($0.rows ?? []).filter { $0.id != row.id } + [row]).sorted { $0.createdAt < $1.createdAt }
          }
        }
        self.readOutbox()
      case .refused(409, "reconfirm-required"):
        guard let rc = MultiplayerReconfirm.decode(body) else {
          self.setA { $0.preview = nil; $0.sentence = "the service answered oddly · nothing was sent"; $0.sentenceTone = .amber }
          return
        }
        let t = self.nowMs
        self.setA {
          $0.preview = MultiplayerQuestionPreview(exact: rc.masked.text, hits: max(1, rc.masked.hits), blocked: false, token: token,
                                                  confirm: rc.confirm)
          $0.previewAt = t
        }
      case .refused(409, "preview-expired"), .refused(409, "blocked-or-unknown-preview"):
        self.setA { $0.preview = nil; $0.sentence = "the preview expired"; $0.sentenceTone = .amber; $0.again = true }
      case .refused(503, "not-saved"):
        self.retryCall = { [weak self] in self?.postQuestion(id, kind: kind, token: token, confirm: confirm) }
        self.setA { $0.sentence = MultiplayerPersonPane.notSaved; $0.sentenceTone = .red; $0.retry = true }
      case let .refused(status, code):
        self.log("mp.ask send refused status=\(status) code=\(code ?? "-")")
        let s = MultiplayerPersonPane.refusalText(status: status, code: code, name: self.name(id))
        self.setA { $0.sentence = s?.0; $0.sentenceTone = s?.1 ?? .amber; if code != "in-progress" { $0.preview = nil } }
      case .failed:
        // Wynik nieznany (zapis mógł się udać): token przepada, więc ponowny gest nie wyśle drugiego zadania; lista
        // mówi, czy pytanie stoi w kolejce.
        self.setA { $0.preview = nil; $0.sentence = "the service didn’t answer · check the list"; $0.sentenceTone = .amber }
        self.readOutbox()
      }
    }
  }

  /// Wycofanie pytania: `canceled` dopiero po zapisie; 503 zostawia wiersz `queued` i `retry`.
  private func cancelQuestion(_ id: String) {
    guard let a = input.person, a.canceling == nil, canEdit(a),
          let r = a.rows?.first(where: { $0.id == id }), r.isOpen || r.cancelHeld else { return }
    setA { $0.canceling = id; $0.sentence = nil; $0.retry = false; $0.again = false }
    client.cancelQuestion(id: id) { [weak self] r in
      guard let self, self.input.person != nil else { return }
      self.setA { $0.canceling = nil }
      switch r {
      case let .ok(d):
        let row = MultiplayerDecode.sent(d)
        self.setA { if let row, let i = $0.rows?.firstIndex(where: { $0.id == id }) { $0.rows?[i] = row } }
        self.readOutbox()
      case .refused(503, "not-saved"):
        // Wiersz bierze `cancelSaved:false` z usługi (lista czytana od razu), nie z tego gestu.
        self.retryCall = { [weak self] in self?.cancelQuestion(id) }
        let row = self.input.person?.rows?.first { $0.id == id }
        let inQueue = row.map { ["queued", "waiting-for-peer", "held"].contains($0.state) || $0.cancelHeld } ?? true
        self.setA {
          $0.sentence = inQueue ? MultiplayerPersonPane.cancelNotSaved : MultiplayerPersonPane.cancelNotSavedOpen
          $0.sentenceTone = .red; $0.retry = true
        }
        self.readOutbox()
      case .refused(409, "finished"):
        // Skończyło się samo (odpowiedź, odmowa, wygaśnięcie): lista pokaże wynik.
        self.readOutbox()
      case let .refused(status, code):
        self.log("mp.ask cancel refused status=\(status) code=\(code ?? "-")")
        let s = MultiplayerPersonPane.refusalText(status: status, code: code, name: self.name(self.input.person?.peerId ?? ""))
        self.setA { $0.sentence = s?.0; $0.sentenceTone = s?.1 ?? .amber }
      case .failed:
        self.setA { $0.sentence = "the service didn’t answer · try again"; $0.sentenceTone = .amber }
        self.readOutbox()
      }
    }
  }

  /// `↵ ask again`: tekst pytania do pola, fokus w polu; niczego nie wysyła.
  private func askAgain(_ id: String) {
    guard let a = input.person, canEdit(a), MultiplayerPersonPane.askable(peer(a.peerId), input) else { return }
    let put: (MultiplayerOutboxItem) -> Void = { [weak self] item in
      self?.setA {
        $0.text = MultiplayerQuestionPane.cleanMultiline(item.quote); $0.preview = nil; $0.focus = .field
        $0.sentence = nil; $0.retry = false; $0.again = false
      }
    }
    if let item = a.items[id] { put(item) } else { readItem(id, then: put) }
  }

  /// `⌘C copy answer` na wierszu odpowiedzi: cała odpowiedź z `outbox/{id}`.
  private func copyAskedAnswer() {
    guard let a = input.person, case let .asked(id) = a.focus else { return }
    // Odpowiedź jest tekstem od osoby: do schowka idzie bez znaków sterujących i zmiany kierunku pisma.
    let clean = a.kind == .agent ? MultiplayerPersonPane.answerText : MultiplayerQuestionPane.cleanMultiline
    if let t = a.items[id]?.answer?.text { copy(clean(t)); return }
    readItem(id) { [weak self] item in if let t = item.answer?.text { self?.copy(clean(t)) } }
  }

  private func setA(_ f: (inout MPAskState) -> Void) {
    guard var a = input.person else { return }
    f(&a)
    set { $0.person = a }
  }

  // MARK: prośba do agenta od osoby

  /// Karta od nowa w łańcuchu: najpierw `GET status`, karta tylko przy włączonym przyjmowaniu.
  private func refreshAgentCard(_ id: String) {
    client.status { [weak self] r in
      guard let self, self.input.agent?.id == id, case let .success(s) = r else { return }
      self.applyStatus(s)
      guard Self.accepting(s), self.input.agent?.id == id else { return }
      self.readAgentCard(id)
    }
  }

  /// `GET inbox/{id}`, jedno `seen` i, przed decyzją, lista „who answers”; wszystko tylko, gdy ostatni odczyt statusu
  /// ma przyjmowanie włączone.
  private func readAgentCard(_ id: String) {
    client.inboxCard(id: id) { [weak self] r in
      guard let self, self.input.agent?.id == id, let s = self.input.status, Self.accepting(s) else { return }
      switch r {
      case let .success(c):
        let t = self.nowMs
        // Karta po decyzji niesie wynik; zdanie o geście sprzed odczytu przepada, chyba że czeka na `retry` (zatrzymanie
        // działa, a usługa go jeszcze nie zapisała).
        let ended = !c.isOpen && c.state != "allowed" && c.state != "working"
        if ended, let r = self.input.agent, r.sentence != nil, !r.saving, !r.retry { self.dropRetry() }
        self.setR {
          $0.card = c; $0.cardAt = t
          // Po końcu karta mówi sama; zatrzymanie z tego ekranu trwa, dopóki karta go nie pokaże.
          if ended, !$0.saving, !$0.retry { $0.sentence = nil }
          // Pole odpowiedzi na pytanie agenta zostaje, dopóki agent nadal czeka na Ciebie.
          let replying = $0.step == .ownerReply && c.superagent?.stage == "asks-owner"
          if !c.isOpen && !replying { $0.step = .card }
          if c.state != "allowed" && c.state != "working" { $0.stopping = false }
        }
        self.set { $0.now = t }
        self.placeInQueue()
        if c.isOpen, c.seenAt == nil, !self.seenSent.contains(id) {
          self.seenSent.insert(id)
          self.client.seen(id: id) { [weak self] r in
            if case let .refused(st, code) = r { self?.log("mp.agent seen refused status=\(st) code=\(code ?? "-")") }
          }
        }
        if c.isOpen { self.readAnswerers(id) }
      case let .failure(.refused(st, code)):
        self.log("mp.agent card refused status=\(st) code=\(code ?? "-")")
        let t = MultiplayerAgentRequestPane.refusalText(status: st, code: code, name: self.agentName)
        self.setR { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber; $0.retry = false }
      case .failure:
        break
      }
    }
  }

  /// Lista „who answers” z usługi. Fokus trzyma się wiersza (`sid`), nie pozycji; wiersz, który zniknął, oddaje fokus
  /// podpowiedzi usługi. Pierwszy odczyt stawia fokus na wykonawcy wybranym ostatnio dla tej osoby.
  private func readAnswerers(_ id: String) {
    client.answerers(id: id) { [weak self] r in
      guard let self, self.input.agent?.id == id, let s = self.input.status, Self.accepting(s), case let .success(a) = r else { return }
      let peer = self.input.agent?.card?.peerId
      let remembered = peer.flatMap { self.answererMemory[$0] }
      self.setR { st in
        st.answerers = a
        let projects = a.codex?.projects ?? []
        if let p = st.project, !projects.contains(where: { $0.id == p }) { st.project = nil }
        if let f = st.pickFocus, !projects.contains(where: { $0.id == f }) { st.pickFocus = projects.first?.id }
        let sessions = a.sessions.map(\.sid)
        if case let .session(sid)? = st.focus, !sessions.contains(sid) { st.focus = nil }
        if st.focus == .project || st.focus == .access, !a.codexInstalled { st.focus = .codex }
        guard st.focus == nil else { return }
        if let m = remembered, m.hasPrefix("session:"), sessions.contains(String(m.dropFirst(8))) {
          st.focus = .session(String(m.dropFirst(8)))
        } else if let m = remembered, m.hasPrefix("codex:"), a.codexInstalled {
          st.focus = .codex
          if st.project == nil { st.project = MultiplayerAgentRequestPane.remembered(String(m.dropFirst(6)), in: projects) }
        } else if let sug = a.suggested, sessions.contains(sug) {
          st.focus = .session(sug)
        } else if a.codexInstalled || sessions.isEmpty {
          st.focus = .codex
        } else {
          st.focus = sessions.first.map { .session($0) }
        }
      }
    }
  }

  private var agentName: String { MultiplayerPane.clean(input.agent?.card?.from.displayName ?? "") }

  /// Karta czeka na decyzję tutaj.
  private func agentOpen(_ r: MPAgentRequestState) -> Bool {
    r.card?.isOpen == true && MultiplayerAgentRequestPane.outcome(r, now: input.now) == nil
  }

  private func agentPress(_ s: MPStroke, _ r: MPAgentRequestState) {
    switch s {
    case .up: agentMove(-1); return
    case .down: agentMove(1); return
    case .shiftEnter: return
    // Hamulec nie stoi w linii klawiszy: `⌘.` działa, gdy ikona jest czynna.
    case .cmdPeriod:
      if let b = model.brake, b.enabled { perform(b.action) }
      return
    default: break
    }
    // `esc` najpierw zdejmuje zdanie stanu (błąd), potem robi to, co stoi w linii.
    if s == .esc, r.sentence != nil, !r.saving {
      dropRetry()
      setR { $0.sentence = nil; $0.retry = false }
      return
    }
    if let k = model.keys.first(where: { $0.stroke == s }) { perform(k.action) }
  }

  private func typeAgent(_ text: String) {
    guard let r = input.agent, !r.saving, (r.step == .reason && agentOpen(r)) || r.step == .ownerReply else { return }
    dropRetry()
    let clean = MultiplayerPane.clean(text.filter { !$0.isNewline })
    // Odpowiedź agentowi może być dłuższa niż powód odmowy (do 2000 znaków, jak pole usługi).
    let cap = r.step == .ownerReply ? 2000 : MultiplayerQuestionPane.reasonMax
    setR { $0.reason = String(($0.reason + clean).prefix(cap)); $0.sentence = nil; $0.retry = false }
  }

  /// `↑↓`: na karcie po wierszach „who answers”, w krokach po wierszach wyboru.
  private func agentMove(_ d: Int) {
    guard let r = input.agent, !r.saving else { return }
    switch r.step {
    case .card:
      let order = MultiplayerAgentRequestPane.order(r)
      guard !order.isEmpty else { return }
      let i = r.focus.flatMap { order.firstIndex(of: $0) } ?? 0
      agentSelect(order[max(0, min(order.count - 1, i + d))])
    case .project:
      let ids = r.answerers?.codex?.projects.map(\.id) ?? []
      guard !ids.isEmpty else { return }
      let i = r.pickFocus.flatMap { ids.firstIndex(of: $0) } ?? 0
      setR { $0.pickFocus = ids[max(0, min(ids.count - 1, i + d))] }
    case .access:
      setR { $0.accessWrite = d > 0 }
    case .reason, .ownerReply:
      break
    }
  }

  /// Nowy wiersz pod fokusem: zdanie i `retry` przepadają (zgoda z innego wiersza nie wraca nawykiem).
  private func agentSelect(_ f: MPAgentRequestState.Focus) {
    guard input.agent?.focus != f else { return }
    dropRetry()
    setR { $0.focus = f; $0.sentence = nil; $0.retry = false }
  }

  /// Klik w wiersz: karta (wykonawca, `project`, `access`) albo wiersz wyboru w kroku.
  private func agentFocus(_ f: MPFocus) {
    guard let r = input.agent, !r.saving, agentOpen(r) else { return }
    switch (r.step, f) {
    case let (.card, .answerer(id)):
      if id == MultiplayerAgentRequestPane.codexRow { agentSelect(.codex) }
      else if r.answerers?.sessions.contains(where: { $0.sid == id }) == true { agentSelect(.session(id)) }
    case (.card, .codexProject) where MultiplayerAgentRequestPane.order(r).contains(.project): agentSelect(.project)
    case (.card, .codexAccess) where MultiplayerAgentRequestPane.order(r).contains(.access): agentSelect(.access)
    case let (.project, .choice(id)) where r.answerers?.codex?.projects.contains(where: { $0.id == id }) == true:
      setR { $0.pickFocus = id }
    case let (.access, .choice(id)): setR { $0.accessWrite = id == "write" }
    default: break
    }
  }

  private func performAgent(_ a: MPAction) {
    guard let r = input.agent else { return }
    let open = agentOpen(r)
    switch a {
    case .later:
      // W czasie zapisu ekran zostaje: wynik musi trafić na ten ekran.
      guard !r.saving else { return }
      let peer = r.card?.peerId
      set {
        $0.agent = nil
        if let peer, MultiplayerPane.focusOrder($0).contains(.person(peer)) { $0.focus = .person(peer) }
      }
      poll()
    case .back:
      guard !r.saving else { return }
      setR { $0.step = .card; $0.sentence = nil; $0.retry = false }
    case .move(let d):
      agentMove(d)
    case .armDecline:
      guard open, !r.saving else { return }
      setR { $0.step = .reason; $0.sentence = nil; $0.retry = false }
    case .sendDecline:
      guard open, !r.saving, r.step == .reason else { return }
      declineAgent(r.id, r.reason)
    case .openProject:
      guard open, !r.saving, r.step == .card, r.answerers?.codexInstalled == true else { return }
      setR { $0.step = .project; $0.pickFocus = $0.project ?? $0.answerers?.codex?.projects.first?.id; $0.sentence = nil; $0.retry = false }
    case .openAccess:
      guard open, !r.saving, r.step == .card, r.project != nil else { return }
      setR { $0.step = .access; $0.accessWrite = $0.write; $0.sentence = nil; $0.retry = false }
    case let .chooseProject(id):
      guard open, !r.saving, r.step == .project, r.answerers?.codex?.projects.contains(where: { $0.id == id }) == true else { return }
      setR { $0.project = id; $0.step = .card; $0.focus = .codex }
    case .keepReadOnly:
      guard open, r.step == .access, !r.accessWrite else { return }
      setR { $0.write = false; $0.step = .card; $0.focus = .codex }
    case .allowChanges:
      // Zapis to podniesienie zaufania: tylko `⌘↵` albo klik pozycji linii klawiszy w kroku `access?`, i dopiero po
      // przerwie od chwili, gdy wiersz zapisu stanął pod fokusem (dwa szybkie kliknięcia w wiersz nie zmieniają trybu).
      guard open, MultiplayerAgentRequestPane.writeArmed(r, now: nowMs) else { return }
      setR { $0.write = true; $0.step = .card; $0.focus = .codex }
    case .allowAgent:
      guard open, !r.saving, r.step == .card, let p = MultiplayerAgentRequestPane.pick(r),
            MultiplayerAgentRequestPane.armed(r, now: nowMs) else { return }
      allowAgent(r.id, p)
    case .stopWork:
      guard let c = r.card, c.state == "allowed" || c.state == "working", !r.stopping else { return }
      stopAgent(r.id)
    case .allowSuperagent, .alwaysAllowSuperagent:
      guard open, !r.saving, r.step == .card, let sa = r.card?.superagent, sa.available, let h = sa.contentHash,
            MultiplayerAgentRequestPane.agentArmed(r, now: nowMs) else { return }
      allowSuperagent(r.id, hash: h, always: a == .alwaysAllowSuperagent)
    case .startAgent:
      guard let c = r.card, c.state == "allowed", !r.saving, let h = c.startHash else { return }
      startAgent(r.id, hash: h)
    case .sendHeldAnswer:
      guard r.card?.state == "answer-ready", !r.saving else { return }
      sendHeld(r.id)
    case .armOwnerReply:
      guard r.card?.superagent?.stage == "asks-owner", !r.saving else { return }
      setR { $0.step = .ownerReply; $0.reason = ""; $0.sentence = nil; $0.retry = false }
    case .sendOwnerReply:
      let t = r.reason.trimmingCharacters(in: .whitespaces)
      guard r.step == .ownerReply, !r.saving, !t.isEmpty else { return }
      ownerReply(r.id, t)
    case .copyAnswer:
      if let t = r.card?.answer?.text { copy(MultiplayerQuestionPane.cleanMultiline(t)) }
    case .retry:
      guard let call = retryCall, r.retry else { return }
      dropRetry()
      setR { $0.sentence = nil; $0.retry = false }
      call()
    default:
      break
    }
  }

  /// Zgoda: wynik dopiero po 200 (usługa zapisała ją, zanim cokolwiek ruszyło); 503 zostawia kartę i `retry` z tym
  /// samym wyborem i skrótem; odmowa wyboru czyta listę od nowa.
  private func allowAgent(_ id: String, _ p: MPAgentPick) {
    setR { $0.saving = true; $0.sentence = nil; $0.retry = false }
    client.allowAgent(id: id, pick: p) { [weak self] r in
      guard let self, self.input.agent?.id == id else { return }
      self.setR { $0.saving = false }
      switch r {
      case .ok:
        let st = self.input.agent
        let a = st?.answerers
        let chosen = a?.codex?.projects.first { $0.id == p.project }
        let project = chosen?.shown
        let session = a?.sessions.first { $0.sid == p.sid }?.name
        if let peer = st?.card?.peerId {
          self.answererMemory[peer] = p.kind == "codex-task" ? "codex:\(chosen?.memoryKey ?? "")" : "session:\(p.sid ?? "")"
          self.memory?.set(self.answererMemory, forKey: MultiplayerPeopleLook.answererKey)
        }
        self.setR {
          $0.card?.state = "allowed"
          $0.card?.executor = MultiplayerInboxCard.Executor(kind: p.kind, project: project, mode: p.mode, session: session)
          $0.step = .card
        }
        self.agentDecided(id)
      case let .refused(status, code):
        self.log("mp.agent allow refused status=\(status) code=\(code ?? "-")")
        if code == "expired" || code == "state-changed" { self.refreshAgentCard(id); return }
        let t = MultiplayerAgentRequestPane.refusalText(status: status, code: code, name: self.agentName)
        let canRetry = status == 503 && code == "not-saved"
        if canRetry { self.retryCall = { [weak self] in self?.allowAgent(id, p) } }
        self.setR { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber; $0.retry = canRetry }
        if ["content-changed", "no-codex", "unknown-session", "codex-session", "bypass-session", "bad-project"].contains(code ?? "") {
          self.refreshAgentCard(id)
        }
        // Przyjmowanie wyłączone poza tym ekranem: świeży status zdejmuje kartę (nic od osoby przy wyłączonym).
        if code == "not-accepting" { self.poll() }
      case .failed:
        // Wynik nieznany: karta od nowa powie, czy zgoda zapisała się (druga zgoda dostałaby `state-changed`).
        let t = MultiplayerAgentRequestPane.refusalText(status: nil, code: nil, name: self.agentName)
        self.setR { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber; $0.retry = false }
        self.refreshAgentCard(id)
      }
    }
  }

  /// Etap 2: zgoda na agenta, który odpowiada (z „Always allow” albo bez). Wynik dopiero po 200; odmowa jedną linią.
  private func allowSuperagent(_ id: String, hash: String, always: Bool) {
    setR { $0.saving = true; $0.sentence = nil; $0.retry = false }
    client.allowSuperagent(id: id, contentHash: hash, always: always) { [weak self] r in
      guard let self, self.input.agent?.id == id else { return }
      self.setR { $0.saving = false }
      switch r {
      case .ok:
        self.setR {
          $0.card?.state = "allowed"
          $0.card?.executor = MultiplayerInboxCard.Executor(kind: "superagent")
          $0.card?.superagent?.stage = "queued"
          $0.card?.superagent?.auto = false
          $0.step = .card
        }
        self.agentDecided(id)
      case let .refused(status, code):
        self.log("mp.superagent allow refused status=\(status) code=\(code ?? "-")")
        if code == "expired" || code == "state-changed" || code == "content-changed" { self.refreshAgentCard(id); return }
        let t: (String, MPTone)? = ["no-claude", "no-projects", "not-for-agent"].contains(code ?? "")
          ? (MPSuperagentText.unavailable(code).lowercased(), .amber)
          : MultiplayerAgentRequestPane.refusalText(status: status, code: code, name: self.agentName)
        let canRetry = status == 503 && code == "not-saved"
        if canRetry { self.retryCall = { [weak self] in self?.allowSuperagent(id, hash: hash, always: always) } }
        self.setR { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber; $0.retry = canRetry }
        if code == "not-accepting" { self.poll() }
      case .failed:
        let t = MultiplayerAgentRequestPane.refusalText(status: nil, code: nil, name: self.agentName)
        self.setR { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber; $0.retry = false }
        self.refreshAgentCard(id)
      }
    }
  }

  /// Etap 2: „Start an agent” — nowa sesja w projekcie dostaje prośbę; karta czyta stan od nowa.
  private func startAgent(_ id: String, hash: String) {
    setR { $0.saving = true; $0.sentence = nil; $0.retry = false }
    client.startAgent(id: id, contentHash: hash) { [weak self] r in
      guard let self, self.input.agent?.id == id else { return }
      self.setR { $0.saving = false }
      switch r {
      case .ok: self.refreshAgentCard(id)
      case let .refused(status, code):
        self.log("mp.superagent start refused status=\(status) code=\(code ?? "-")")
        let t: (String, MPTone) = code == "spawn-failed" || code == "no-spawn" ? ("couldn’t start an agent · try again", .amber)
          : (MultiplayerAgentRequestPane.refusalText(status: status, code: code, name: self.agentName) ?? ("refused", .amber))
        self.setR { $0.sentence = t.0; $0.sentenceTone = t.1 }
        self.refreshAgentCard(id)
      case .failed:
        self.refreshAgentCard(id)
      }
    }
  }

  /// Etap 2: odpowiedź trzymana do przejrzenia wychodzi po kliknięciu.
  private func sendHeld(_ id: String) {
    setR { $0.saving = true; $0.sentence = nil; $0.retry = false }
    client.sendHeld(id: id) { [weak self] r in
      guard let self, self.input.agent?.id == id else { return }
      self.setR { $0.saving = false }
      if case let .refused(status, code) = r {
        let t = MultiplayerAgentRequestPane.refusalText(status: status, code: code, name: self.agentName)
        self.setR { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber }
      }
      self.refreshAgentCard(id)
    }
  }

  /// Etap 2: odpowiedź na pytanie agenta; agent czyta jeszcze raz.
  private func ownerReply(_ id: String, _ text: String) {
    setR { $0.saving = true; $0.sentence = nil; $0.retry = false }
    client.ownerReply(id: id, text: text) { [weak self] r in
      guard let self, self.input.agent?.id == id else { return }
      self.setR { $0.saving = false }
      switch r {
      case .ok:
        self.setR { $0.step = .card; $0.reason = ""; $0.card?.superagent?.stage = "queued"; $0.card?.superagent?.ownerAsk?.replied = true }
        self.refreshAgentCard(id)
      case let .refused(status, code):
        let t = MultiplayerAgentRequestPane.refusalText(status: status, code: code, name: self.agentName)
        self.setR { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber }
      case .failed:
        self.refreshAgentCard(id)
      }
    }
  }

  private func declineAgent(_ id: String, _ reason: String) {
    let r0 = reason.trimmingCharacters(in: .whitespaces)
    setR { $0.saving = true; $0.sentence = nil; $0.retry = false }
    client.declineQuestion(id: id, reason: r0) { [weak self] r in
      guard let self, self.input.agent?.id == id else { return }
      self.setR { $0.saving = false }
      switch r {
      case .ok:
        let t = self.nowMs
        self.setR { $0.card?.state = "declined"; $0.card?.declineText = r0.isEmpty ? nil : r0; $0.card?.decidedAt = t; $0.step = .card }
        self.agentDecided(id)
      case let .refused(status, code):
        self.log("mp.agent decline refused status=\(status) code=\(code ?? "-")")
        if code == "expired" || code == "state-changed" { self.refreshAgentCard(id); return }
        var t = MultiplayerAgentRequestPane.refusalText(status: status, code: code, name: self.agentName)
        if code == "not-saved" { t = (MultiplayerQuestionPane.notSaved, .red) }
        let canRetry = status == 503 && code == "not-saved"
        if canRetry { self.retryCall = { [weak self] in self?.declineAgent(id, reason) } }
        self.setR { $0.sentence = t?.0; $0.sentenceTone = t?.1 ?? .amber; $0.retry = canRetry }
      case .failed:
        self.setR { $0.sentence = "the service didn’t answer · try again"; $0.sentenceTone = .amber; $0.retry = false }
        self.refreshAgentCard(id)
      }
    }
  }

  /// Zatrzymanie: „stopping” do odpowiedzi usługi i dalej, dopóki karta nie powie, czym się skończyło; słowo
  /// „stopped” tylko z karty (`stop: confirmed`).
  private func stopAgent(_ id: String) {
    setR { $0.stopping = true; $0.sentence = nil; $0.retry = false }
    client.stopAgent(id: id) { [weak self] r in
      guard let self, self.input.agent?.id == id else { return }
      switch r {
      case .ok:
        self.refreshAgentCard(id)
      case .refused(503, "not-saved"):
        // Zatrzymanie działa od razu; nie zapisane, więc druga osoba jeszcze go nie widzi (mówi to karta: `declineSaved`).
        // `retry` tylko zapisuje.
        self.retryCall = { [weak self] in self?.stopAgent(id) }
        self.setR { $0.sentence = "the stop isn’t saved yet"; $0.sentenceTone = .red; $0.retry = true }
        self.refreshAgentCard(id)
      case let .refused(status, code):
        self.log("mp.agent stop refused status=\(status) code=\(code ?? "-")")
        let t = MultiplayerAgentRequestPane.refusalText(status: status, code: code, name: self.agentName)
        self.setR { $0.stopping = false; $0.sentence = code == "state-changed" ? nil : t?.0; $0.sentenceTone = t?.1 ?? .amber }
        self.refreshAgentCard(id)
      case .failed:
        // Nie wiadomo, czy zatrzymanie doszło: hamulec wraca (drugi gest to ta sama, bezpieczna prośba), a karta
        // czytana od nowa pokaże, czym się skończyło.
        self.setR { $0.stopping = false; $0.sentence = "the service didn’t answer · try again"; $0.sentenceTone = .amber }
        self.refreshAgentCard(id)
      }
    }
  }

  /// Po decyzji: karta od nowa, a gdy od tej osoby czeka coś jeszcze, po 2 s następna rzecz (nowa karta uzbraja
  /// zgodę od nowa, więc podwójny gest nie zatwierdza następnej prośby).
  private func agentDecided(_ id: String) {
    refreshAgentCard(id)
    client.inbox { [weak self] r in
      guard let self, case let .success(rows) = r else { return }
      let t = self.nowMs
      self.set { $0.inbox = rows.filter { MultiplayerInboxRow.shownKinds.contains($0.kind) }; $0.inboxAt = t }
      let peer = self.input.agent?.card?.peerId
      guard let next = rows.filter({ $0.peerId != nil && $0.peerId == peer && $0.isOpenItem && $0.id != id })
        .min(by: { $0.deliveredAt < $1.deliveredAt }) else { return }
      self.later(2) { [weak self] in
        guard let self, self.input.agent?.id == id else { return }
        self.openQuestion(next.id)
      }
    }
  }

  /// Zmiana stanu ekranu prośby; wybór, który stanął na ekranie (inny wiersz, projekt, tryb albo inna treść zakresu),
  /// uzbraja zgodę od nowa od tej chwili.
  private func setR(_ f: (inout MPAgentRequestState) -> Void) {
    guard var r = input.agent else { return }
    let wasWrite = r.step == .access && r.accessWrite
    f(&r)
    let key = MultiplayerAgentRequestPane.pick(r)?.key ?? ""
    if key != r.armKey { r.armKey = key; r.armedAt = nowMs }
    let offer = r.card?.superagent?.available == true && r.card?.superagent?.contentHash != nil
    if offer, r.agentArmedAt == nil { r.agentArmedAt = nowMs } else if !offer { r.agentArmedAt = nil }
    if r.step == .access && r.accessWrite && !wasWrite { r.writeArmedAt = nowMs }
    set { $0.agent = r }
  }

  private func setQ(_ f: (inout MPQuestionState) -> Void) {
    guard var q = input.question else { return }
    f(&q)
    set { $0.question = q }
  }

  private func set(_ f: (inout MultiplayerPaneInput) -> Void) {
    let before = input
    f(&input)
    if input != before { onChange?() }
  }
}
