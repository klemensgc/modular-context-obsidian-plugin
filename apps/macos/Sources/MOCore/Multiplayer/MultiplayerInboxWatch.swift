// Pytania od osób poza oknem Ustawień: znak przy wcięciu (jedna głowa osoby z bursztynowym krążkiem `?` na prawym
// końcu prawego skrzydła pasa) i powiadomienie systemowe. Czysta logika bez AppKit: odczyt `GET status`, `GET peers`
// i `GET inbox` przez `MultiplayerClient`, decyzja, co pokazać, a samo powiadomienie oddaje atrapie albo centrum
// powiadomień aplikacji (`MultiplayerNotifying`).
//
// Zasady, które ten plik pilnuje (testy w `MultiplayerQuestionTests`):
//   · przy wyłączonym Multiplayerze (flaga albo przełącznik) nic nie jest czytane, znaku nie ma, powiadomień nie ma;
//   · przy wyłączonym przyjmowaniu (`acceptRequests:false`) nic od osób: bez znaku i bez powiadomień; pytania, o których
//     jeszcze nie powiadomiono, dają powiadomienie dopiero po włączeniu;
//   · znak i powiadomienie dają otwarte pytania (`ask-person`) i otwarte prośby do agenta (`ask-agent`), jedna liczba
//     dla obu; inne rodzaje nie mają w becie ekranu;
//   · znak stoi od doręczenia pytania do odpowiedzi, odmowy albo wygaśnięcia; samo otwarcie ekranu go nie gasi;
//     przy kilku czekających pytaniach krążek niesie liczbę;
//   · najwyżej jedno powiadomienie na parę, dopóki cokolwiek od niej jest nieobejrzane (`seenAt`); następne dopiero
//     po obejrzeniu albo zakończeniu wszystkich jej pytań; bez przypomnień, bez treści pytania i loginu (ekran
//     blokady); nie wychodzi, gdy człowiek właśnie czyta pytanie tej osoby w oknie aplikacji na wierzchu;
//   · zaproszenie kodem nie daje powiadomienia systemowego (najtańszy spam); zostaje karta pod wcięciem i wiersz
//     w Settings; prośba o parę, która przyszła przez WŁASNY link zaproszenia tego Maca (`invited-in` z `viaLink`), daje
//     jedno powiadomienie na parę („<imię> opened your invite”, bez linku, kodu i treści), bez przypomnień; znika
//     z Centrum powiadomień, gdy prośba przestała czekać (Connect, Decline, para usunięta);
//   · para trafia do „powiadomionych” dopiero po udanym dodaniu powiadomienia; przy odmowie systemu czekająca pozycja
//     czeka na zgodę (bez ponawiania co takt) i dostaje swoje jedno powiadomienie, gdy zgoda się pojawi;
//   · dodanie, które kończy się błędem mimo zgody systemu, nie jest ponawiane co takt: najwyżej `errorRetries` kolejnych
//     prób z rosnącym odstępem (`errorBackoff`), potem cisza do następnej zmiany stanu tej pozycji (inne pierwsze
//     nieobejrzane pytanie pary, koniec prośby, wyłączenie Multiplayera albo przyjmowania);
//   · powiadomienie znika z Centrum powiadomień, gdy jego pytanie przestało czekać (odpowiedź, odmowa, wygaśnięcie,
//     zamknięcie przez usługę), przy wyłączonym przyjmowaniu i przy wyłączonym Multiplayerze;
//   · prośby agentów tego Maca czekające na „Send” (etap 4, `asksWaiting` z `GET board`) dolicza licznik w pasku menu;
//     nie dają znaku przy wcięciu ani powiadomienia (prośba stoi w rozmowie z osobą, a przy osobie w kolumnie People
//     kropka z `asksWaitingPeers`); bez odczytu zostaje poprzednia liczba, przy wyłączonym Multiplayerze zero;
//   · w czasie odczytu pęku kluczy (`holding`, np. okno pęku czeka na człowieka po geście w panelu) strażnik
//     przeczekuje: nic nie czyta, niczego nie dostarcza, nie zdejmuje znaku ani powiadomień.
import Foundation

/// Powiadomienie systemowe o pytaniu od osoby.
public struct MultiplayerNotice: Equatable, Sendable {
  public enum Target: Equatable, Sendable {
    /// Ekran pytania (`inbox/{id}`).
    case question(String)
    /// Karta zgody na parę z własnego linku (`peerId`) w People pod wcięciem.
    case pair(String)
  }
  public var id: String
  public var title: String
  public var body: String
  public var target: Target
}

/// Centrum powiadomień (w aplikacji `UNUserNotificationCenter`, w testach atrapa).
public protocol MultiplayerNotifying: AnyObject {
  /// Dodaje powiadomienie; `done(true)` dopiero po udanym dodaniu, `done(false)` przy braku zgody systemu (albo poza
  /// aplikacją). Może wołać `done` później i na wątku głównym.
  func deliver(_ n: MultiplayerNotice, done: @escaping (Bool) -> Void)
  /// Zgoda systemu na powiadomienia jest teraz (tylko odczyt ustawień, bez okna zgody).
  func allowedNow(_ done: @escaping (Bool) -> Void)
  /// Zdejmuje dostarczone powiadomienia o tych pytaniach (`MultiplayerNotice.id`).
  func withdraw(ids: [String])
}

/// Znak przy wcięciu: czyja głowa, jaka barwa, ile pytań czeka i które otworzyć klikiem.
public struct MultiplayerBandAsk: Equatable, Sendable {
  public var peerId: String
  public var metal: String
  public var count: Int
  public var questionId: String

  public init(peerId: String, metal: String, count: Int, questionId: String) {
    self.peerId = peerId
    self.metal = metal
    self.count = count
    self.questionId = questionId
  }
}

public final class MultiplayerInboxWatch {
  public static let interval: TimeInterval = 3
  /// Odstępy kolejnych prób po błędzie dodania mimo zgody systemu; po ostatniej cisza do zmiany stanu pozycji.
  public static let errorBackoff: [TimeInterval] = [30, 120, 600]
  public static var errorRetries: Int { errorBackoff.count }

  private let client: MultiplayerClient
  private weak var notifier: MultiplayerNotifying?
  private let isOn: () -> Bool
  private let holding: () -> Bool
  private let showing: (MultiplayerNotice.Target) -> Bool
  private let metals: () -> [String: String]
  private let log: (String) -> Void
  private let now: () -> Date
  /// Błędy dodania mimo zgody systemu (klucz jak w `refused`): które powiadomienie, ile błędów, kiedy następna próba.
  private var errors: [String: (id: String, count: Int, retryAt: Date)] = [:]
  /// Pary, o których już powiadomiono, dopóki coś od nich jest nieobejrzane.
  private var notified: Set<String> = []
  /// Pary, których powiadomienie jest w drodze (dodanie czeka na system).
  private var sending: Set<String> = []
  /// Pary, których powiadomienie system odrzucił (brak zgody): czekają, aż zgoda się pojawi.
  private var refused: Set<String> = []
  /// Prośby o parę z własnego linku (`peerId`), o których już powiadomiono, dopóki czekają.
  private var pairsNotified: Set<String> = []
  /// Pytania i prośby o parę (`MultiplayerNotice.id`), o których wyszło powiadomienie i którego jeszcze nie zdjęto.
  private var shown: Set<String> = []
  /// Ostatnie prośby o parę z własnego linku (do zdejmowania i do ponowienia po zgodzie systemu).
  private var linkWaiting: [MultiplayerPeer] = []
  private var busy = false
  private var asking = false

  public private(set) var band: MultiplayerBandAsk?
  /// Czekające pytania (do licznika i do wiersza w Ustawieniach).
  public private(set) var waiting: [MultiplayerInboxRow] = []
  /// Etap 4: prośby agentów tego Maca czekające na „Send” (`GET board`); do licznika w pasku menu.
  public private(set) var asksWaiting = 0
  /// Etap 4: pary, do których te prośby idą (kropka przy osobie w kolumnie People).
  public private(set) var asksWaitingPeers: Set<String> = []
  public var onChange: (() -> Void)?

  /// - Parameters:
  ///   - isOn: flaga i przełącznik Multiplayera na tym Macu (bez nich nic nie jest czytane).
  ///   - holding: ponowny odczyt pęku kluczy w toku; takt nic wtedy nie zmienia.
  ///   - showing: człowiek właśnie widzi ten cel w oknie aplikacji na wierzchu (wtedy bez powiadomienia).
  ///   - metals: barwy głów osób przydzielone przez aplikację (`MultiplayerPeopleLook.metalKey`).
  public init(client: MultiplayerClient, notifier: MultiplayerNotifying?, isOn: @escaping () -> Bool,
              holding: @escaping () -> Bool = { false },
              showing: @escaping (MultiplayerNotice.Target) -> Bool = { _ in false },
              metals: @escaping () -> [String: String] = { [:] }, log: @escaping (String) -> Void = { _ in },
              now: @escaping () -> Date = Date.init) {
    self.now = now
    self.client = client
    self.notifier = notifier
    self.isOn = isOn
    self.holding = holding
    self.showing = showing
    self.metals = metals
    self.log = log
  }

  /// Powiadomienia, które już wiszą w Centrum powiadomień (z poprzedniego uruchomienia aplikacji): strażnik zdejmie
  /// je jak własne, a para takiego pytania nie dostaje drugiego powiadomienia.
  public func adopt(_ questionIds: [String]) { shown.formUnion(questionIds) }

  /// Jeden odczyt: status (wyłącznik przyjmowania), pary (nazwy, zaproszenia) i skrzynka.
  public func tick() {
    // Odczyt pęku w toku: stan przełącznika chwilowo nieznany, więc nic się nie zmienia (ani czytanie, ani zdjęcie).
    if holding() { return }
    guard isOn() else { clear(withdraw: true); return }
    guard !busy else { return }
    busy = true
    client.status { [weak self] st in
      guard let self else { return }
      if self.holding() { self.busy = false; return }
      let accepting: Bool
      switch st {
      case let .success(s) where s.enabled: accepting = s.acceptRequests
      case .success: self.busy = false; self.clear(withdraw: true); return
      // Usługa nie odpowiedziała: znak znika, a powiadomienie zostaje (klik i tak czyta status od nowa).
      case .failure: self.busy = false; self.clear(withdraw: false); return
      }
      self.client.peers { [weak self] pr in
        guard let self else { return }
        // Bez odczytu par prośby o parę zostają, jak były (nic nie znika i nic nie wraca drugi raz).
        let peers = try? pr.get()
        self.client.inbox { [weak self] ir in
          guard let self else { return }
          if !self.holding(), self.isOn(), case let .success(rows) = ir { self.apply(rows: rows, peers: peers, accepting: accepting) }
          // Etap 4: prośby agentów tego Maca (niezależne od przyjmowania pytań od osób).
          self.client.asksWaiting { [weak self] br in
            guard let self else { return }
            self.busy = false
            guard !self.holding(), self.isOn(), case let .success(a) = br,
                  a.count != self.asksWaiting || a.peers != self.asksWaitingPeers else { return }
            self.asksWaiting = a.count
            self.asksWaitingPeers = a.peers
            self.onChange?()
          }
        }
      }
    }
  }

  /// Bez znaku i bez listy; `withdraw` zdejmuje też wszystkie dostarczone powiadomienia (Multiplayer wyłączony).
  private func clear(withdraw: Bool) {
    if withdraw { retract(shown); errors = [:] }
    guard band != nil || !waiting.isEmpty || asksWaiting != 0 || !asksWaitingPeers.isEmpty else { return }
    band = nil
    waiting = []
    asksWaiting = 0
    asksWaitingPeers = []
    onChange?()
  }

  private func apply(rows: [MultiplayerInboxRow], peers: [MultiplayerPeer]?, accepting: Bool) {
    // Przy wyłączonym przyjmowaniu nic od osób; `notified` zostaje, więc nic nie przepada i nic się nie powtarza.
    let open = accepting ? rows.filter(\.isOpenItem).sorted { $0.deliveredAt < $1.deliveredAt } : []
    if let peers { linkWaiting = accepting ? peers.filter(Self.isLinkRequest) : [] }
    // Powiadomienie o pytaniu albo prośbie o parę, które już nie czeka (albo przy wyłączonym przyjmowaniu), znika
    // z Centrum powiadomień.
    retract(shown.subtracting(open.map(\.id) + linkWaiting.map { Self.pairNotice($0.peerId) }))
    pairsNotified.formIntersection(linkWaiting.map(\.peerId))
    // Powiadomienie z poprzedniego uruchomienia, które wciąż wisi: ta prośba nie dostaje drugiego.
    pairsNotified.formUnion(linkWaiting.filter { shown.contains(Self.pairNotice($0.peerId)) }.map(\.peerId))
    if accepting {
      notifyPairs(open, peers: peers ?? [])
      notifyLinks()
      recheckRefused()
    } else {
      // Wyłączone przyjmowanie to zmiana stanu: po włączeniu błędne dodanie dostaje znowu swoje próby.
      errors = [:]
    }
    let next: MultiplayerBandAsk? = open.first.map { r in
      let pid = r.peerId ?? ""
      return MultiplayerBandAsk(peerId: pid, metal: metals()[pid] ?? MultiplayerPeopleLook.metals[0], count: open.count, questionId: r.id)
    }
    if next != band || open != waiting {
      band = next
      waiting = open
      onChange?()
    }
  }

  private func retract(_ ids: Set<String>) {
    guard !ids.isEmpty else { return }
    shown.subtract(ids)
    notifier?.withdraw(ids: ids.sorted())
    log("mp.notice withdrawn")
  }

  /// Para nadawcy; starsza usługa bez `peerId` daje login.
  private static func pair(_ r: MultiplayerInboxRow) -> String { r.peerId ?? "login:\(r.from.login)" }

  /// Prośba o parę, która przyszła przez własny link zaproszenia tego Maca (karta „<imię> opened your invite”).
  /// Zaproszenie kodem (bez `viaLink`) nie liczy się tu nigdy.
  static func isLinkRequest(_ p: MultiplayerPeer) -> Bool { p.state == "invited-in" && p.viaLink == true }

  /// Identyfikator powiadomienia o prośbie o parę (inny niż identyfikatory pytań).
  static func pairNotice(_ peerId: String) -> String { "pair." + peerId }

  /// Klucz pary w `sending` i `refused` dla prośby o parę (osobno od pytań tej samej osoby).
  private static func linkKey(_ peerId: String) -> String { "link:" + peerId }

  /// Nazwa do powiadomienia: bez znaków sterujących, przycięta.
  private static func short(_ s: String) -> String {
    let n = MultiplayerPane.clean(s)
    return n.count <= MultiplayerPane.personNameMax ? n : String(n.prefix(MultiplayerPane.personNameMax - 1)) + "…"
  }

  /// Jedno powiadomienie systemowe na parę o prośbie z własnego linku: bez linku, kodu, loginu i treści. Klik otwiera
  /// People pod wcięciem z kartą zgody. Bez przypomnień; wraca dopiero nowa prośba po zakończeniu poprzedniej.
  private func notifyLinks() {
    for p in linkWaiting where !pairsNotified.contains(p.peerId) {
      let key = Self.linkKey(p.peerId)
      guard !sending.contains(key), !refused.contains(key), !errorWaits(key) else { continue }
      let target = MultiplayerNotice.Target.pair(p.peerId)
      if showing(target) { pairsNotified.insert(p.peerId); continue }
      let id = Self.pairNotice(p.peerId)
      let name = Self.short(p.displayName.isEmpty ? "Someone" : p.displayName)
      send(MultiplayerNotice(id: id, title: "\(name) opened your invite", body: "Open modularOS to connect", target: target),
           key: key, logWord: "pair") { [weak self] in self?.pairsNotified.insert(p.peerId) }
    }
  }

  /// Dodanie przez centrum powiadomień; wpis o powiadomieniu (`accepted`) dopiero po udanym dodaniu. Odmowa systemu
  /// odkłada pozycję do chwili, gdy zgoda się pojawi (bez ponawiania w każdym takcie).
  private func send(_ n: MultiplayerNotice, key: String, logWord: String, accepted: @escaping () -> Void) {
    sending.insert(key)
    notifier?.deliver(n) { [weak self] ok in
      guard let self else { return }
      self.sending.remove(key)
      if ok {
        accepted()
        self.shown.insert(n.id)
        self.log("mp.notice \(logWord)")
      } else {
        self.refused.insert(key)
        self.log("mp.notice not-allowed")
        // Zgoda systemu jest, a dodanie i tak się nie udało: błąd liczy się do prób z rosnącym odstępem.
        self.notifier?.allowedNow { [weak self] allowed in
          guard let self, allowed, self.refused.contains(key) else { return }
          self.noteError(key, id: n.id)
        }
      }
    }
  }

  /// Błąd dodania mimo zgody: następna próba po odstępie z `errorBackoff`; po ostatnim cisza do zmiany stanu.
  private func noteError(_ key: String, id: String) {
    let count = (errors[key].map { $0.id == id ? $0.count : 0 } ?? 0) + 1
    let wait = count <= Self.errorBackoff.count ? Self.errorBackoff[count - 1] : .infinity
    errors[key] = (id, count, wait.isFinite ? now().addingTimeInterval(wait) : .distantFuture)
    log(count > Self.errorRetries ? "mp.notice error-quiet" : "mp.notice error")
  }

  /// Pozycja po błędzie mimo zgody czeka na swój odstęp, a po wyczerpaniu prób na zmianę stanu.
  private func errorWaits(_ key: String) -> Bool {
    guard let e = errors[key] else { return false }
    return e.count > Self.errorRetries || now() < e.retryAt
  }

  /// Zmiana stanu pozycji (inne powiadomienie dla tej samej pary): błędy poprzedniego nie wstrzymują nowego.
  private func resetErrors(_ key: String, id: String) {
    guard let e = errors[key], e.id != id else { return }
    errors[key] = nil
    refused.remove(key)
  }

  /// Pozycje odłożone po odmowie systemu: jeden odczyt ustawień zgody na takt (bez okna zgody); gdy zgoda jest,
  /// odkładanie znika, a następny takt powiadamia każdą z nich raz.
  private func recheckRefused() {
    guard !refused.isEmpty, !asking, let n = notifier else { return }
    asking = true
    n.allowedNow { [weak self] ok in
      guard let self else { return }
      self.asking = false
      // Z odkładania schodzi pozycja czekająca na zgodę i pozycja po błędzie, której odstęp minął (bez wyczerpanych).
      if ok { self.refused = self.refused.filter(self.errorWaits) }
    }
  }

  /// Jedno powiadomienie na parę, dopóki coś od niej jest nieobejrzane: para wraca do puli, gdy wszystkie jej otwarte
  /// pytania są obejrzane albo zakończone.
  private func notifyPairs(_ open: [MultiplayerInboxRow], peers: [MultiplayerPeer]) {
    let byId = Dictionary(peers.map { ($0.peerId, $0) }, uniquingKeysWith: { a, _ in a })
    func name(_ r: MultiplayerInboxRow) -> String {
      let n = MultiplayerPane.clean(r.peerId.flatMap { byId[$0]?.displayName } ?? r.from.displayName)
      return n.count <= MultiplayerPane.personNameMax ? n : String(n.prefix(MultiplayerPane.personNameMax - 1)) + "…"
    }
    let unseen = open.filter { $0.seenAt == nil }
    let pairs = Set(unseen.map(Self.pair))
    notified.formIntersection(pairs)
    // Odłożona po odmowie para, której nic już nie czeka, nie wraca (prośby o parę mają własne klucze `link:`).
    let links = Set(linkWaiting.map { Self.linkKey($0.peerId) })
    refused = refused.filter { k in k.hasPrefix("link:") ? links.contains(k) : pairs.contains(k) }
    errors = errors.filter { k, _ in k.hasPrefix("link:") ? links.contains(k) : pairs.contains(k) }
    notified.formUnion(unseen.filter { shown.contains($0.id) }.map(Self.pair))
    var started: Set<String> = []
    for r in unseen where !notified.contains(Self.pair(r)) {
      let key = Self.pair(r)
      // Pierwsze nieobejrzane pytanie pary decyduje za całą parę (następne tej pary w tym takcie są pomijane).
      guard !started.contains(key) else { continue }
      started.insert(key)
      if !sending.contains(key) { resetErrors(key, id: r.id) }
      guard !sending.contains(key), !refused.contains(key), !errorWaits(key) else { continue }
      if open.contains(where: { Self.pair($0) == key && showing(.question($0.id)) }) { notified.insert(key); continue }
      let min = max(1, Int((r.remainingMs / 60_000).rounded(.up)))
      // Prośba do agenta: ten sam ekran i te same reguły; bez treści, loginu i nazwy projektu.
      let agent = r.kind == "ask-agent"
      send(MultiplayerNotice(id: r.id, title: agent ? "\(name(r)) asks your agent" : "\(name(r)) asks you a question",
                             body: agent ? "Open modularOS to allow or decline · expires in \(min) min"
                                         : "Open modularOS to answer · expires in \(min) min", target: .question(r.id)),
           key: key, logWord: agent ? "agent" : "question") { [weak self] in self?.notified.insert(key) }
    }
  }
}
