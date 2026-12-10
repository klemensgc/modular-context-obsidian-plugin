// Co widać przy wcięciu z prawego skrzydła: znaki Twoich Maków i sowa People. Jedno miejsce prawdy dla trzech dróg
// (prawy klik na znaku albo sowie „Hide from the notch”, przycisk w nagłówku People, podmenu „Visible in the notch”
// w menu ikony modularOS). Czysta logika i mały magazyn w ustawieniach aplikacji (`UserDefaults`), bez AppKit.
//
// Zasady, których pilnuje (testy w `NotchVisibilityTests`):
//   · ukrycie to wyłącznie widok przy wcięciu: para zostaje sparowana, prompty z tamtego Maca, karta sterowania, ślad
//     „From <Mac>” i pytania od ludzi działają jak dotąd; usługa niczego się nie dowiaduje;
//   · ukryty Mac jest zapisany po trwałym identyfikatorze pary (`peerId`), nie po nazwie; wpis znika, gdy pary już
//     nie ma w odczycie `GET own`, a przy wyłączonym dodatku Other Macs w odczycie `GET peers` przy budowaniu podmenu
//     (żadnych martwych identyfikatorów); zapis przeżywa restart aplikacji;
//   · ukryty Mac nie jest odpytywany o agentów (`OwnBand.own(_:hidden:)`); jego etykieta (`1`, `2`…) zostaje ta sama
//     co w liście po prawej;
//   · Hide zawsze chowa (decyzja właściciela, MULTIPLAYER-OD-NOWA §3): ukryta sowa nie wraca sama, także gdy coś czeka
//     na decyzję człowieka; przywraca ją tylko człowiek (podmenu „Visible in the notch”). To, co czeka (pytanie od
//     osoby, prośba do agenta, karta osoby w „Waiting for you”: prośba o sparowanie, porównanie kodów), liczy
//     `waitingCount` — licznik na ikonie modularOS w pasku menu i wiersz w jej menu, z ukryciem i bez; powiadomienie
//     o nowej prośbie bez zmian;
//   · nazwy Maków zostają w aplikacji (menu i podpowiedź); nic stąd nie wychodzi przez polecenie modularos.
import Foundation

/// Słowa ukrywania przy wcięciu (wzór: „Hide” przy sesjach agentów).
public enum NotchVisibilityCopy {
  /// Pozycja menu prawego kliku na znaku Maca i na sowie oraz przycisk w nagłówku People.
  public static let hide = "Hide from the notch"
  /// Podpowiedź przycisku „Hide from the notch” w nagłówku People (Hide zawsze chowa; prośby liczy ikona w pasku menu).
  public static let hideHelp = "Hides the People owl. Requests still show on the modularOS menu-bar icon."
  /// Podmenu w menu ikony modularOS.
  public static let menuTitle = "Visible in the notch"
  /// Pozycja sowy w podmenu.
  public static let people = "People"
  /// Zdanie pod nieaktywnymi pozycjami Maków przy wyłączonym dodatku Other Macs.
  public static let macsOff = "Turn on \(Plugins.info(.otherMacs).title) in \(AgentCopy.settingsPath(.plugins)) to show your Macs here."
  /// Ciche słowo przy wierszu ukrytego Maca w Settings › Plugins › Multiplayer.
  public static let hiddenWord = "Hidden from the notch"
}

/// Stan widoczności: ukryte Maki po `peerId` i ukryta sowa People.
public struct NotchVisibility: Equatable, Sendable, Codable {
  public var hiddenMacs: Set<String>
  public var peopleHidden: Bool

  public init(hiddenMacs: Set<String> = [], peopleHidden: Bool = false) {
    self.hiddenMacs = hiddenMacs
    self.peopleHidden = peopleHidden
  }

  public func macHidden(_ peerId: String) -> Bool { hiddenMacs.contains(peerId) }

  /// Znaki do pasa: bez ukrytych Maków (kolejność i etykiety pozostałych bez zmian).
  public func visibleMacs(_ cells: [MacSignCell]) -> [MacSignCell] {
    hiddenMacs.isEmpty ? cells : cells.filter { !hiddenMacs.contains($0.peerId) }
  }

  /// Coś czeka na decyzję człowieka: pytanie od osoby albo prośba do agenta (`count`) albo karta osoby w „Waiting for
  /// you” (`pairing`, `RightPeople.pairRequest`).
  public static func waiting(_ o: MacWingOwl) -> Bool { o.count > 0 || o.pairing }

  /// Liczba czekających próśb do licznika na ikonie w pasku menu: pytania od osób i prośby do agentów (`asks`, ten sam
  /// odczyt skrzynki co liczba przy sowie) plus jedna karta osoby w „Waiting for you” (`pairing`). Zero bez
  /// Multiplayera. Ukrycie sowy niczego tu nie zmienia.
  public static func waitingCount(asks: Int, pairing: Bool, multiplayerOn: Bool) -> Int {
    guard multiplayerOn else { return 0 }
    return max(0, asks) + (pairing ? 1 : 0)
  }

  /// Sowa do pasa: ukryta znika zawsze (nie wraca sama, gdy coś czeka; czekające liczy licznik w pasku menu).
  public func owl(_ o: MacWingOwl?) -> MacWingOwl? {
    peopleHidden ? nil : o
  }

  /// Wpisy par, których już nie ma (`ids` = wszystkie pary własnych Maków z odczytu, w każdym stanie).
  public func pruned(keeping ids: Set<String>) -> NotchVisibility {
    var v = self
    v.hiddenMacs.formIntersection(ids)
    return v
  }
}

/// Zapis w ustawieniach aplikacji. Wątek główny.
public final class NotchVisibilityStore {
  public static let macsKey = "notch.hiddenMacs"
  public static let peopleKey = "notch.peopleHidden"
  public static let shared = NotchVisibilityStore(storage: .standard)

  private let storage: UserDefaults
  private var observers: [UUID: () -> Void] = [:]

  public private(set) var value: NotchVisibility

  public init(storage: UserDefaults) {
    self.storage = storage
    let macs = storage.stringArray(forKey: Self.macsKey) ?? []
    value = NotchVisibility(hiddenMacs: Set(macs.filter(MultiplayerClient.safeId)),
                            peopleHidden: storage.bool(forKey: Self.peopleKey))
  }

  /// Zmiana stanu (pas przelicza się od razu).
  @discardableResult
  public func observe(_ f: @escaping () -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    return id
  }

  public func removeObserver(_ id: UUID) { observers[id] = nil }

  public func setMac(_ peerId: String, hidden: Bool) {
    guard MultiplayerClient.safeId(peerId) else { return }
    var v = value
    if hidden { v.hiddenMacs.insert(peerId) } else { v.hiddenMacs.remove(peerId) }
    set(v)
  }

  public func setPeople(hidden: Bool) {
    var v = value
    v.peopleHidden = hidden
    set(v)
  }

  /// Pozycja podmenu „Visible in the notch”: klik przełącza.
  public func toggle(_ item: NotchMenuItem.Target) {
    switch item {
    case .people: setPeople(hidden: !value.peopleHidden)
    case let .mac(id): setMac(id, hidden: !value.macHidden(id))
    }
  }

  /// Odczyt par własnych Maków (wszystkie stany): wpisy usuniętych par znikają.
  public func forget(keeping ids: Set<String>) { set(value.pruned(keeping: ids)) }

  /// Odczyt wszystkich par (`GET peers`, każdy stan i rodzaj) przy wyłączonym dodatku Other Macs, kiedy `GET own` nie
  /// jest czytany: wpisy par, których już nie ma, znikają. nil = par jeszcze nie odczytano (nic się nie zmienia).
  public func forget(peers: [MultiplayerPeer]?) {
    guard let peers else { return }
    forget(keeping: Set(peers.map(\.peerId)))
  }

  private func set(_ v: NotchVisibility) {
    guard v != value else { return }
    value = v
    storage.set(v.hiddenMacs.sorted(), forKey: Self.macsKey)
    storage.set(v.peopleHidden, forKey: Self.peopleKey)
    for o in observers.values { o() }
  }
}

// MARK: - podmenu w menu ikony

/// Pozycja podmenu „Visible in the notch”: znacznik = widać przy wcięciu.
public struct NotchMenuItem: Equatable, Sendable {
  public enum Target: Equatable, Sendable {
    case people
    case mac(String)
  }

  public var target: Target
  public var title: String
  public var checked: Bool
  public var enabled: Bool
}

/// Podmenu „Visible in the notch”: „People” (gdy jest para z osobą) i każdy aktywnie sparowany własny Mac z nazwą;
/// przy wyłączonym dodatku Other Macs pozycje Maków są nieaktywne, a pod nimi stoi jedno zdanie.
public struct NotchMenu: Equatable, Sendable {
  public var items: [NotchMenuItem]
  /// Zdanie pod pozycjami (nil = bez zdania).
  public var note: String?

  /// Własny Mac w podmenu.
  public struct Mac: Equatable, Sendable {
    public var peerId: String
    public var name: String
    public init(peerId: String, name: String) {
      self.peerId = peerId
      self.name = name
    }
  }

  /// nil = pozycji w menu nie ma (żadnej pary).
  public static func make(people: Bool, macs: [Mac], macsOn: Bool, visibility v: NotchVisibility) -> NotchMenu? {
    var items: [NotchMenuItem] = []
    if people {
      items.append(NotchMenuItem(target: .people, title: NotchVisibilityCopy.people, checked: !v.peopleHidden, enabled: true))
    }
    for m in macs {
      let name = m.name.isEmpty ? "Mac" : m.name
      items.append(NotchMenuItem(target: .mac(m.peerId), title: name, checked: !v.macHidden(m.peerId), enabled: macsOn))
    }
    guard !items.isEmpty else { return nil }
    return NotchMenu(items: items, note: macsOn || macs.isEmpty ? nil : NotchVisibilityCopy.macsOff)
  }

  /// Podmenu w menu ikony (`StatusMenu.notchMenu()`): bez Multiplayera nil. Przy wyłączonym dodatku Other Macs
  /// (`GET own` stoi) najpierw czyści w magazynie wpisy par, których już nie ma w odczycie wszystkich par, a Maki bierze
  /// z tej listy; przy włączonym bierze znaki pasa (`bandMacs`), a wpisy czyści odczyt `GET own`.
  public static func build(multiplayerOn: Bool, macsPlugin: Bool, bandMacs: [Mac], peers: [MultiplayerPeer]?,
                           intents: [String: String], people: Bool, store: NotchVisibilityStore) -> NotchMenu? {
    guard multiplayerOn else { return nil }
    if !macsPlugin { store.forget(peers: peers) }
    let macs = macsPlugin ? bandMacs : ownMacs(peers: peers ?? [], intents: intents)
    return make(people: people, macs: macs, macsOn: macsPlugin, visibility: store.value)
  }

  /// Własne Maki z listy par (`GET peers`), gdy sterownik znaków nie czyta (`GET own` stoi przy wyłączonym dodatku):
  /// aktywne pary, które nie są osobami.
  public static func ownMacs(peers: [MultiplayerPeer], intents: [String: String]) -> [Mac] {
    peers.filter { $0.state == "active" && !MultiplayerPane.isPerson($0, intents: intents) }
      .map { Mac(peerId: $0.peerId, name: OwnText.clean($0.displayName, 40)) }
  }
}
