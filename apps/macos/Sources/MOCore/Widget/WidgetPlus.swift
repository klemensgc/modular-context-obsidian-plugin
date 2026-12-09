// „+” przy kropkach wcięcia: nowy agent z własnym promptem człowieka albo z promptem przygotowanym przez superagenta.
// Czysty automat bez AppKit, sieci i zegara — kontroler wykonuje efekty (`WidgetPlusEffect`) i podaje wyniki z powrotem
// z tym samym `token`.
//
//   „+” (widoczny tylko przy rozwiniętym wcięciu albo otwartym polu, `visible`) → pole (compose): tekst, pole wyboru
//   „Add context from my other agents” (`assist`, pamiętane przez sterownik), folder, narzędzie.
//   · pole wyboru odznaczone: główny przycisk „Start” → `.spawn` od razu z dosłownym tekstem pola (bez modelu,
//     bez karty pośredniej; w trakcie pole stoi z „Starting…”, błąd wraca jednym zdaniem pod polem);
//   · zaznaczone: główny przycisk „Prepare” → prośba do superagenta (`.prepare`, plan z `spawnFor`, bez persony) →
//     „Preparing…” → karta: tekst superagenta (niebieska obwódka) albo, gdy model zawiódł, tekst człowieka bez zmian
//     (zwykła obwódka i jedno zdanie). Agent rusza dopiero po „Start” na karcie. „Edit” wraca do pola z treścią
//     karty; tam głównym przyciskiem jest „Start” (dokładnie tekst z pola), a „Prepare” zostaje obok.
//   Enter w polu = `submit()`: to samo co główny przycisk, z jednym wyjątkiem: w polu po „Edit” przy zaznaczonym polu
//   wyboru Enter nic nie robi (tekst superagenta rusza wyłącznie kliknięciem).
//
// Twarda zasada: `.spawn` powstaje WYŁĄCZNIE w `start()`, czyli z kliknięcia „Start” albo z Enter przy odznaczonym
// polu wyboru. `prepare()`, wynik przygotowania, wybór folderu, pole wyboru, zamknięcie i upływ czasu nigdy go nie
// dają. Drugi `start()` w trakcie uruchamiania nic nie robi (podwójne kliknięcie = jeden agent). Wynik o starym
// `token` jest pomijany (Cancel przy „Preparing…”).
//
// Pole przewodnika (`openGuide`, krok 3 okna „Get started”): widoczny i edytowalny prompt przewodnika (niezaznaczony),
// stały folder przewodnika i Claude Code, bez pola wyboru „Add context…” i bez „Prepare”: zawsze droga bezpośrednia.
// Enter przy nietkniętym, podstawionym tekście (przewodnik albo przykład z „Show me”) nic nie robi — startuje wyłącznie
// kliknięcie „Start”. „Start” daje najpierw `.launchGuide` (folder, skill i wpis na liście projektów zakłada dopiero
// sterownik), a `.spawn` z nazwą „Guide” powstaje dopiero z udanego wyniku tego kroku (`guideReady`, ten sam `token`).
// Otwarcie przewodnika nie nadpisuje tekstu, który człowiek już wpisał: szkic zostaje, a zdanie pod polem mówi dlaczego
// (`guideBlocked` pozwala oknie „Get started” zostać otwartym i powiedzieć to samo przed otwarciem pola).
// Folder przewodnika nigdy nie jest domyślnym folderem zwykłego pola: po polu przewodnika wraca folder sprzed niego,
// a domyślny folder z migawki pomija projekty przewodnika (`guideFolders`), dopóki człowiek sam ich nie wybierze.
import Foundation

/// Narzędzie nowego agenta (`provider` w `POST /api/spawn`).
public enum WidgetPlusProvider: String, Equatable, Sendable, CaseIterable {
  case claude, codex
  public var title: String { self == .claude ? "Claude Code" : "Codex" }
}

/// Folder, w którym wolno uruchomić agenta (projekt usługi z `canSpawn`).
public struct WidgetPlusFolder: Equatable, Sendable {
  public var id: String
  /// Nazwa do pokazania: ścieżka z „~”, gdy krótka, inaczej nazwa projektu.
  public var label: String

  public init(id: String, label: String) {
    self.id = id
    self.label = label
  }

  /// Folder z wiersza `projects[]`: krótka ścieżka (`~/site`) albo nazwa projektu.
  public static func from(_ p: WidgetProjectRow, home: String = NSHomeDirectory()) -> WidgetPlusFolder {
    var path = p.cwd
    if !home.isEmpty, path == home || path.hasPrefix(home + "/") { path = "~" + path.dropFirst(home.count) }
    let label = !path.isEmpty && path.count <= WidgetPlusLayout.folderChars ? path : (p.label.isEmpty ? path : p.label)
    return WidgetPlusFolder(id: p.id, label: label)
  }
}

/// Karta nowego agenta przed „Start”.
public struct WidgetPlusCard: Equatable, Sendable {
  public var title: String
  public var folder: WidgetPlusFolder
  public var provider: WidgetPlusProvider
  /// Dokładnie ten tekst idzie do `POST /api/spawn` po kliknięciu „Start”.
  public var prompt: String
  /// Treść przygotował superagent (niebieska obwódka); false = tekst człowieka (zwykła obwódka).
  public var bySuperagent: Bool
  /// Jedno zdanie, gdy model zawiódł (tekst człowieka bez zmian).
  public var note: String?
  /// Błąd uruchomienia albo tekstu jednym zdaniem.
  public var error: String?

  public init(title: String, folder: WidgetPlusFolder, provider: WidgetPlusProvider, prompt: String, bySuperagent: Bool,
              note: String? = nil, error: String? = nil) {
    self.title = title
    self.folder = folder
    self.provider = provider
    self.prompt = prompt
    self.bySuperagent = bySuperagent
    self.note = note
    self.error = error
  }

  /// Nagłówek karty: „New agent · <tytuł>” i osobno „in <folder>”.
  public var heading: String { "New agent · \(title)" }
}

/// Pole „+” otwarte dla przewodnika: prompt, stały folder i zdania pod polem (bez ścieżek i bez stanu na dysku).
public struct WidgetPlusGuide: Equatable, Sendable {
  /// Prompt podstawiony w polu (zaczyna się od wywołania skilla przewodnika).
  public var prompt: String
  /// Napis pigułki folderu: „modularOS-guide (new folder)” albo „modularOS-guide”.
  public var folderLabel: String
  /// Zdanie pod polem: okno Terminala i folder.
  public var note: String
  /// Dodatkowe zdanie (np. przewodnik ruszy bez dawnych promptów); nil = bez.
  public var warning: String?

  public init(prompt: String, folderLabel: String, note: String, warning: String? = nil) {
    self.prompt = prompt; self.folderLabel = folderLabel; self.note = note; self.warning = warning
  }
}

/// Główny przycisk pola.
public enum WidgetPlusPrimary: Equatable, Sendable {
  case start, prepare
  public var title: String { self == .start ? "Start" : "Prepare" }
}

public enum WidgetPlusPhase: Equatable, Sendable {
  /// Pole tekstowe z wyborem folderu i narzędzia.
  case compose
  /// Czeka na superagenta („Preparing…”, Cancel).
  case preparing
  /// Karta z promptem (Start, Edit, Cancel).
  case card
  /// „Start” kliknięty, czeka na usługę (z karty albo, gdy `direct`, prosto z pola).
  case starting
}

/// Efekt do wykonania przez kontroler.
public enum WidgetPlusEffect: Equatable, Sendable {
  /// Plan z `spawnFor` (bez persony): tekst człowieka i projekt.
  case prepare(token: Int, message: String, project: String)
  /// Przerwij trwające przygotowanie (Cancel, zamknięcie).
  case cancelPrepare
  /// `POST /api/spawn` z `confirm:true` — wyłącznie z `start()` (przewodnik: z `guideReady` po kliknięciu „Start”).
  case spawn(token: Int, CommanderSpawn)
  /// Przewodnik po „Start”: folder, skill i `POST /api/projects/add`; wynik wraca do `guideReady` z tym `token`.
  case launchGuide(token: Int, prompt: String)
  /// Systemowy wybór folderu i `POST /api/projects/add`.
  case chooseFolder
  /// Zapamiętaj stan pola wyboru „Add context from my other agents” (ustawienie aplikacji).
  case rememberAssist(Bool)
  /// Klasa do dziennika (bez treści).
  case log(String)
}

public enum WidgetPlusCopy {
  /// Pole wyboru pod polem tekstu: prompt przygotowuje superagent.
  public static let assist = "Add context from my other agents"
  public static let placeholder = "What should the new agent do?"
  public static let busy = "The superagent is busy. Try again in a moment."
  public static let asWritten = "Couldn't add context from your other agents. This is your text as written."
  public static let terminal = "Opens in a new Terminal window."
  public static let preparing = "Preparing…"
  public static let starting = "Starting…"
  public static let chooseFolder = "Choose folder…"
  public static let noFolders = "No folders yet. Choose one to start an agent in."
  public static let needsFolder = "Choose a folder for the new agent."
  public static let badText = "This text can't start an agent. Remove the dash at the start or shorten it."
  public static let folderFailed = "Couldn't add that folder."
  /// Otwarcie przewodnika przy polu z własnym tekstem człowieka: tekst zostaje (okno „Get started” zostaje otwarte).
  public static let guideKeptDraft = "Your text is still here. Press Cancel, then click again in Get started."
  /// Odmowa sterowania Terminalem przy starcie przewodnika (rozpoznana odmowa Automatyzacji z usługi).
  public static let guideTerminal = "Claude didn't start: Terminal didn't open. In System Settings › Privacy & Security › Automation, allow modularOS to control Terminal, then click Start again."
}

public enum WidgetPlusLayout {
  /// Pole kliknięcia „+” w pasie (pt): co najmniej 22 × 22.
  public static let hit: CGFloat = 22
  /// Znak „+” (pt).
  public static let glyph: CGFloat = 13
  /// Najdłuższa ścieżka pokazana zamiast nazwy projektu.
  public static let folderChars = 24
  /// Pole: najwyżej 3 linie, potem przewijanie.
  public static let fieldLines = 3
  /// Karta: prompt do tylu linii, dłuższy z „Show more”.
  public static let promptLines = 6
  /// Krótki tytuł: najwyżej tyle znaków.
  public static let titleChars = 32
}

/// Wiersz przycisków pola „+”: pigułka folderu, narzędzie, „Cancel” i przyciski główne w szerokości pola.
/// Czysty rachunek na szerokościach (widok mierzy napisy tymi samymi krojami): przyciski nigdy nie są skracane,
/// pierwsza oddaje miejsce pigułka folderu (nazwa skrócona w środku, najwyżej do `folderMin`), a gdy i tak się nie
/// mieści — wybory idą do pierwszego wiersza, przyciski do drugiego (wyrównane do prawej).
/// Liczba wierszy i szerokość pigułki są stałe dla danego pola: liczy je najszerszy zestaw przycisków, jaki pole może
/// pokazać (`layout(…, buttonSets:)`), więc pole wyboru, „Starting…” ani pole po „Edit” nie przestawiają układu.
public struct WidgetPlusRow: Equatable, Sendable {
  /// Odstęp między elementami wiersza (`HStack(spacing:)`).
  public static let spacing: CGFloat = 8
  /// Najmniejszy odstęp przed przyciskami (`Spacer(minLength:)`).
  public static let minGap: CGFloat = 4
  /// Odstęp między pierwszym a drugim wierszem.
  public static let rowGap: CGFloat = 4
  /// Najmniej tyle znaków nazwy folderu po skróceniu w środku (pełna nazwa zostaje w menu).
  public static let folderMinChars = 10

  /// Dwa wiersze: wybory wyżej, przyciski niżej.
  public var twoRows: Bool
  /// Szerokość pigułki folderu (≤ naturalnej; mniejsza = nazwa skrócona w środku).
  public var folderWidth: CGFloat

  public init(twoRows: Bool, folderWidth: CGFloat) {
    self.twoRows = twoRows
    self.folderWidth = folderWidth
  }

  /// Układ w szerokości `width`: `folder` = naturalna szerokość pigułki folderu, `folderMin` = jej szerokość po
  /// skróceniu do `folderMinChars` znaków, `tool` = narzędzie (pigułka albo napis), `buttons` = „Cancel” i przyciski
  /// główne w kolejności.
  public static func layout(width: CGFloat, folder: CGFloat, folderMin: CGFloat, tool: CGFloat,
                            buttons: [CGFloat]) -> WidgetPlusRow {
    let lower = min(folder, folderMin)
    let room = width - fixed(tool: tool, buttons: buttons)
    if room >= lower { return WidgetPlusRow(twoRows: false, folderWidth: min(folder, room)) }
    // Pierwszy wiersz: folder, narzędzie i odstęp do prawej krawędzi.
    let top = width - tool - 2 * spacing - minGap
    return WidgetPlusRow(twoRows: true, folderWidth: max(0, min(folder, top)))
  }

  /// Układ stały dla pola: ten sam wynik przy każdym zestawie przycisków z `buttonSets` (liczony z najszerszego).
  public static func layout(width: CGFloat, folder: CGFloat, folderMin: CGFloat, tool: CGFloat,
                            buttonSets: [[CGFloat]]) -> WidgetPlusRow {
    let widest = buttonSets.max { fixed(tool: tool, buttons: $0) < fixed(tool: tool, buttons: $1) } ?? []
    return layout(width: width, folder: folder, folderMin: folderMin, tool: tool, buttons: widest)
  }

  /// Jeden wiersz bez pigułki folderu: narzędzie, odstęp przed przyciskami, przyciski i odstępy między elementami.
  public static func fixed(tool: CGFloat, buttons: [CGFloat]) -> CGFloat {
    let items = 3 + buttons.count  // folder, narzędzie, odstęp, przyciski
    return tool + minGap + buttons.reduce(0, +) + CGFloat(items - 1) * spacing
  }

  /// Szerokości wierszy po ułożeniu (do sprawdzenia, że każdy mieści się w polu).
  public func rowWidths(tool: CGFloat, buttons: [CGFloat]) -> [CGFloat] {
    let b = buttons.reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * Self.spacing
    if !twoRows { return [folderWidth + Self.fixed(tool: tool, buttons: buttons)] }
    return [folderWidth + 2 * Self.spacing + tool + Self.minGap, Self.minGap + Self.spacing + b]
  }
}

/// Miejsce pola i karty „+” w treści wcięcia.
public enum WidgetPlusStack {
  /// Otwarta karta pytania albo zgody ma pierwszeństwo: stoi nad polem i kartą „+”, które jej nie spychają w dół.
  public static func below(_ lines: WidgetLinesBody?) -> Bool { lines?.open != nil }
  /// Wysokość, którą może zająć „+”: sufit treści pod pasem minus reszta treści. Dłuższy prompt przewija się w karcie.
  public static func room(maxBody: CGFloat, rest: CGFloat) -> CGFloat { max(0, maxBody - rest) }
}

/// Porażka przygotowania folderu przewodnika (przed `POST /api/spawn`): prawdziwe zdanie pod polem.
public struct WidgetPlusGuideFailure: Error, Equatable, Sendable {
  public var text: String
  public init(_ text: String) { self.text = text }
}

public struct WidgetPlus: Equatable, Sendable {
  public private(set) var open = false
  public private(set) var phase: WidgetPlusPhase = .compose
  public private(set) var draft = ""
  public private(set) var folder: WidgetPlusFolder?
  public private(set) var provider: WidgetPlusProvider = .claude
  public private(set) var card: WidgetPlusCard?
  /// Pole otwarte przez „Edit”: „Start” uruchamia dokładnie tekst z pola, bez przepisywania.
  public private(set) var editing = false
  /// Pole wyboru „Add context from my other agents”: zaznaczone = „Prepare” (superagent), odznaczone = „Start”.
  /// Nie zeruje się przy zamknięciu (pamięta je też sterownik między uruchomieniami aplikacji).
  public private(set) var assist = false
  /// Uruchamianie poszło prosto z pola (własny prompt): w trakcie widać pole, błąd wraca do pola.
  public private(set) var direct = false
  /// Jedno zdanie pod polem (zajęty superagent, brak folderu, zły tekst).
  public private(set) var notice: String?
  /// Foldery z migawki (projekty z `canSpawn`) i czy wolno wybrać Codex.
  public private(set) var folders: [WidgetPlusFolder] = []
  public private(set) var codexAllowed = false
  /// Nowy agent otworzy się w oknie Terminala (z migawki usługi; nil = nie wiadomo → bez zdania).
  public private(set) var opensTerminal = false
  /// „Show more” rozwinięte na karcie.
  public private(set) var expanded = false
  private var token = 0
  /// Folder wybrany przez człowieka (nie podmieniamy go domyślnym przy kolejnej migawce).
  private var folderChosen = false
  /// Folder prośby z chwili „Prepare”: karta powstaje w nim, choćby migawka w czasie przygotowania zmieniła listę.
  public private(set) var pendingProject: WidgetPlusFolder?
  /// W polu stoi przykładowe zdanie z „Show me” (zaznaczone: pisanie je zastępuje); gaśnie przy pierwszej zmianie.
  public private(set) var example = false
  /// Pole przewodnika (nil = zwykłe pole).
  public private(set) var guide: WidgetPlusGuide?
  /// Tekst przewodnika z chwili „Start” (do `.spawn` po udanym przygotowaniu folderu).
  private var guidePrompt: String?
  /// Folder zwykłego pola sprzed otwarcia pola przewodnika (wraca po nim, także po udanym starcie przewodnika).
  private var folderBeforeGuide: WidgetPlusFolder?
  private var chosenBeforeGuide = false
  /// Projekty folderu przewodnika (z migawki i z udanego startu): nigdy domyślny folder zwykłego pola.
  public private(set) var guideFolders: Set<String> = []
  /// Domyślny folder z ostatniej migawki.
  private var defaultId: String?

  public init() {}

  /// „+” jest w pasie: usługa odpowiada i umie uruchamiać agentów.
  public static func available(linkUp: Bool, mine: Bool, spawnAvailable: Bool?) -> Bool {
    linkUp && mine && spawnAvailable != false
  }

  /// „+” widać (i przyjmuje kliknięcia) tylko przy rozwiniętym wcięciu — ten sam warunek, który rozwija listę — albo
  /// przy otwartym polu lub karcie. W spoczynku jego miejsce w pasie stoi puste.
  public static func visible(expanded: Bool, open: Bool) -> Bool { expanded || open }

  /// Główny przycisk pola: po „Edit” zawsze „Start” (tekst z pola), inaczej według pola wyboru.
  public var primary: WidgetPlusPrimary { guide != nil || editing || !assist ? .start : .prepare }

  /// W polu stoi podstawiony tekst, którego człowiek nie zmienił (przykład albo prompt przewodnika).
  public var untouched: Bool { example || (guide.map { draft == $0.prompt } ?? false) }

  // MARK: migawka

  /// Dane z migawki: foldery (kolejność usługi), domyślny folder, Codex, okno Terminala. `guideFolders` = projekty
  /// folderu przewodnika (pomijane przy wyborze domyślnego folderu).
  public mutating func update(folders: [WidgetPlusFolder], defaultId: String?, codex: Bool, opensTerminal: Bool,
                              guideFolders: Set<String> = []) {
    self.folders = folders
    codexAllowed = codex
    if !codex, provider == .codex { provider = .claude }
    self.opensTerminal = opensTerminal
    self.guideFolders.formUnion(guideFolders)
    let present = folder.map { f in folders.contains { $0.id == f.id } } ?? false
    if let f = folder, present, let fresh = folders.first(where: { $0.id == f.id }) { folder = fresh }
    // Folder przewodnika, którego człowiek sam nie wybrał, nie zostaje w zwykłym polu.
    let guideOwn = folder.map { self.guideFolders.contains($0.id) } ?? false
    // Poza polem (przygotowanie, karta, uruchamianie) folder stoi: zmienia go tylko człowiek. Pole przewodnika ma
    // własny, stały folder.
    self.defaultId = defaultId
    if guide == nil, !present || guideOwn, !folderChosen, !open || phase == .compose { folder = usualDefault() }
  }

  /// Domyślny folder zwykłego pola z ostatniej migawki, bez folderu przewodnika.
  private func usualDefault() -> WidgetPlusFolder? {
    let usable = folders.filter { !guideFolders.contains($0.id) }
    return defaultId.flatMap { id in usable.first { $0.id == id } } ?? usable.first
  }

  /// Domyślny folder: projekt najświeższego własnego agenta, inaczej pierwszy folder z listy. Projekty z `avoid`
  /// (folder przewodnika) nigdy nie są domyślne; gdy zostaje tylko taki, domyślnego folderu nie ma.
  public static func defaultFolder(agents: [WidgetAgent], mine: [String], folders: [WidgetPlusFolder],
                                   avoid: Set<String> = []) -> String? {
    let usable = folders.filter { !avoid.contains($0.id) }
    let ids = Set(usable.map(\.id))
    let own = Set(mine)
    let fresh = agents.filter { own.contains($0.id) && !$0.closed }
      .sorted { ($0.lastActive ?? 0) > ($1.lastActive ?? 0) }
      .compactMap { $0.project?.id }.first { ids.contains($0) }
    return fresh ?? usable.first?.id
  }

  // MARK: pole

  /// Klik w „+”: otwiera pole albo zamyka całość (jak Cancel).
  public mutating func toggle() -> [WidgetPlusEffect] {
    if open { return cancel() }
    open = true
    phase = .compose
    draft = ""
    card = nil
    editing = false
    notice = nil
    expanded = false
    example = false
    guide = nil
    return [.log("plus.open")]
  }

  /// „Show me” (ostatni krok listy „Get started”): pole otwarte z jednym przykładowym zdaniem do podmiany. Niczego nie
  /// uruchamia — agent startuje dopiero po „Start” w polu.
  public mutating func openExample(_ text: String) -> [WidgetPlusEffect] {
    var fx: [WidgetPlusEffect] = []
    if !open { fx = toggle() }
    guard phase == .compose, !editing, guide == nil else { return fx }
    // Tekst wpisany przez człowieka zostaje (przykład tylko do pustego pola albo w miejsce poprzedniego przykładu).
    guard example || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fx }
    draft = text
    example = true
    return fx + [.log("plus.example")]
  }

  /// Pole jest zajęte i pole przewodnika by go nie zastąpiło: karta, „Preparing…”, „Starting…” albo tekst, który
  /// człowiek napisał sam.
  public var guideBlocked: Bool {
    guard open else { return false }
    guard phase == .compose else { return true }
    return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !untouched
  }

  /// „Set up with Claude”: pole z promptem przewodnika (widoczny, niezaznaczony), folderem przewodnika i Claude Code.
  /// Niczego nie zakłada i nie uruchamia. Własny tekst człowieka w otwartym polu zostaje (zdanie pod polem).
  public mutating func openGuide(_ g: WidgetPlusGuide) -> [WidgetPlusEffect] {
    if open {
      guard phase == .compose else { return [] }
      if guideBlocked {
        notice = WidgetPlusCopy.guideKeptDraft
        return [.log("plus.guide kept-draft")]
      }
    } else {
      _ = toggle()
    }
    if guide == nil {
      folderBeforeGuide = folder
      chosenBeforeGuide = folderChosen
    }
    editing = false
    example = false
    guide = g
    draft = g.prompt
    provider = .claude
    notice = nil
    return [.log("plus.guide")]
  }

  public mutating func type(_ text: String) {
    guard open, phase == .compose else { return }
    if text != draft { example = false }
    draft = text
    if notice != nil, notice != WidgetPlusCopy.noFolders { notice = nil }
  }

  public mutating func pickFolder(_ id: String) {
    guard open, guide == nil, phase == .compose || phase == .card, let f = folders.first(where: { $0.id == id }) else { return }
    folder = f
    folderChosen = true
    if notice == WidgetPlusCopy.needsFolder { notice = nil }
  }

  /// Stan pola wyboru z ustawień (przy otwieraniu pola); niczego nie zapisuje ani nie uruchamia.
  public mutating func restoreAssist(_ on: Bool) {
    guard !open || phase == .compose else { return }
    assist = on
  }

  /// Klik w pole wyboru albo w jego napis: przełącza i każe zapamiętać. Niczego nie uruchamia.
  public mutating func toggleAssist() -> [WidgetPlusEffect] {
    guard open, phase == .compose, guide == nil else { return [] }
    assist.toggle()
    return [.rememberAssist(assist)]
  }

  /// Enter w polu: to samo co główny przycisk („Start” albo „Prepare”); pusty tekst nic nie robi. W polu po „Edit”
  /// przy zaznaczonym polu wyboru Enter nic nie robi: tekst superagenta rusza wyłącznie kliknięciem „Start”.
  public mutating func submit() -> [WidgetPlusEffect] {
    guard open, phase == .compose, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
    if editing && assist { return [] }
    // Podstawiony tekst, którego człowiek nie napisał, rusza wyłącznie kliknięciem „Start”.
    if untouched { return [] }
    return primary == .start ? start() : prepare()
  }

  public mutating func pickProvider(_ p: WidgetPlusProvider) {
    guard open, phase == .compose, guide == nil, p == .claude || codexAllowed else { return }
    provider = p
  }

  /// „Choose folder…”: systemowy wybór folderu (kontroler) i `POST /api/projects/add`.
  public mutating func chooseFolder() -> [WidgetPlusEffect] {
    guard open, phase == .compose, guide == nil else { return [] }
    return [.chooseFolder]
  }

  /// Folder dodany trasą `projects/add`: wybrany od razu, także zanim pojawi się w migawce.
  public mutating func folderAdded(_ f: WidgetPlusFolder?) {
    guard open, guide == nil else { return }
    guard let f else {
      notice = WidgetPlusCopy.folderFailed
      return
    }
    if !folders.contains(where: { $0.id == f.id }) { folders.append(f) }
    folder = f
    folderChosen = true
    notice = nil
  }

  /// „Prepare” (pole wyboru zaznaczone): prośba do superagenta. Nigdy nie uruchamia agenta. Przy odznaczonym polu
  /// wyboru nic nie robi — tekst człowieka nie idzie do modelu.
  public mutating func prepare() -> [WidgetPlusEffect] {
    guard open, phase == .compose, assist, guide == nil else { return [] }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    guard let f = folder else {
      notice = folders.isEmpty ? WidgetPlusCopy.noFolders : WidgetPlusCopy.needsFolder
      return []
    }
    token += 1
    phase = .preparing
    pendingProject = f
    notice = nil
    editing = false
    return [.log("plus.prepare"), .prepare(token: token, message: text, project: f.id)]
  }

  /// Wynik przygotowania. Sukces z użytecznym promptem = karta superagenta; zajęty = zdanie przy polu; reszta = karta
  /// z tekstem człowieka bez zmian. Nigdy nie uruchamia agenta.
  public mutating func prepared(token t: Int, _ r: Result<CommanderPlanReply, CommanderFailure>) -> [WidgetPlusEffect] {
    guard open, phase == .preparing, t == token, let f = pendingProject ?? folder else { return [] }
    pendingProject = nil
    folder = f
    switch r {
    case let .success(reply):
      if let s = reply.plan.spawn, s.project == f.id, let p = CommanderClient.spawnPrompt(s.prompt),
         !p.lowercased().contains("knows:") {
        card = WidgetPlusCard(title: WidgetPlus.shortTitle(reply: reply.plan.reply, prompt: p), folder: f,
                              provider: provider, prompt: p, bySuperagent: true)
        phase = .card
        expanded = false
        return [.log("plus.prepared ok")]
      }
      asWritten(f)
      return [.log("plus.prepared as-written")]
    case .failure(.busy):
      phase = .compose
      notice = WidgetPlusCopy.busy
      return [.log("plus.prepared busy")]
    case let .failure(e):
      asWritten(f)
      return [.log("plus.prepared fail=\(BubbleModel.code(e))")]
    }
  }

  private mutating func asWritten(_ f: WidgetPlusFolder) {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let p = CommanderClient.spawnPrompt(text)
    card = WidgetPlusCard(title: WidgetPlus.shortTitle(reply: nil, prompt: p ?? text), folder: f, provider: provider,
                          prompt: p ?? text, bySuperagent: false, note: WidgetPlusCopy.asWritten,
                          error: p == nil ? WidgetPlusCopy.badText : nil)
    phase = .card
    expanded = false
  }

  // MARK: karta

  /// „Edit”: pole z treścią karty do poprawienia. „Start” z pola uruchamia potem dokładnie ten tekst.
  public mutating func edit() {
    guard open, phase == .card, let c = card else { return }
    draft = c.prompt
    editing = true
    phase = .compose
    notice = nil
  }

  public mutating func showMore() {
    guard phase == .card || phase == .starting else { return }
    expanded = true
  }

  /// „Start” — JEDYNA droga do `.spawn`. Z karty: jej prompt; z pola po „Edit”: dokładnie tekst z pola; z pola przy
  /// odznaczonym polu wyboru: dosłowny tekst człowieka od razu (bez modelu i bez karty).
  public mutating func start() -> [WidgetPlusEffect] {
    guard open else { return [] }
    let base: WidgetPlusCard
    switch phase {
    case .compose where guide != nil:
      return startGuide()
    case .card:
      guard let c = card else { return [] }
      base = c
    case .compose where !editing && !assist:
      return startDirect()
    case .compose where editing:
      guard let f = folder else {
        notice = WidgetPlusCopy.needsFolder
        return []
      }
      let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return [] }
      base = WidgetPlusCard(title: WidgetPlus.shortTitle(reply: card?.title, prompt: text), folder: f, provider: provider,
                            prompt: text, bySuperagent: false)
    default:
      return []
    }
    guard let p = CommanderClient.spawnPrompt(base.prompt) else {
      var c = base
      c.error = WidgetPlusCopy.badText
      card = c
      phase = .card
      return []
    }
    var c = base
    c.prompt = p
    c.error = nil
    card = c
    editing = false
    phase = .starting
    token += 1
    return [.log("plus.start \(c.bySuperagent ? "prepared" : "as-written")"),
            .spawn(token: token, CommanderSpawn(project: c.folder.id, projectLabel: c.folder.label, prompt: p,
                                                provider: c.provider.rawValue))]
  }

  /// Własny prompt prosto z pola: ta sama normalizacja co dotąd (`CommanderClient.spawnPrompt`: jedna linia, limit
  /// długości, bez wiodącego myślnika), tekst nie przechodzi przez model, bez karty pośredniej.
  private mutating func startDirect() -> [WidgetPlusEffect] {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    guard let f = folder else {
      notice = folders.isEmpty ? WidgetPlusCopy.noFolders : WidgetPlusCopy.needsFolder
      return []
    }
    guard let p = CommanderClient.spawnPrompt(text) else {
      notice = WidgetPlusCopy.badText
      return []
    }
    card = WidgetPlusCard(title: WidgetPlus.shortTitle(reply: nil, prompt: p), folder: f, provider: provider, prompt: p,
                          bySuperagent: false)
    notice = nil
    direct = true
    phase = .starting
    token += 1
    return [.log("plus.start own"),
            .spawn(token: token, CommanderSpawn(project: f.id, projectLabel: f.label, prompt: p, provider: provider.rawValue))]
  }

  /// „Start” w polu przewodnika: tekst z pola (te same reguły co zawsze), potem przygotowanie folderu przez sterownik.
  private mutating func startGuide() -> [WidgetPlusEffect] {
    guard let g = guide else { return [] }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    guard let p = CommanderClient.spawnPrompt(text) else {
      notice = WidgetPlusCopy.badText
      return []
    }
    card = WidgetPlusCard(title: AgentGuideSkill.agentName, folder: WidgetPlusFolder(id: "", label: g.folderLabel),
                          provider: .claude, prompt: p, bySuperagent: false)
    guidePrompt = p
    notice = nil
    direct = true
    phase = .starting
    token += 1
    return [.log("plus.start guide"), .launchGuide(token: token, prompt: p)]
  }

  /// Wynik przygotowania folderu przewodnika: folder z listy projektów = `.spawn` drogą bezpośrednią z nazwą „Guide”;
  /// błąd = zdanie pod polem, tekst zostaje do ponownego „Start”.
  public mutating func guideReady(token t: Int, _ r: Result<WidgetPlusFolder, WidgetPlusGuideFailure>) -> [WidgetPlusEffect] {
    guard open, phase == .starting, t == token, guide != nil, let p = guidePrompt else { return [] }
    switch r {
    case let .success(f):
      guideFolders.insert(f.id)
      card?.folder = f
      return [.log("plus.guide ready"),
              .spawn(token: token, CommanderSpawn(project: f.id, projectLabel: f.label, prompt: p, provider: WidgetPlusProvider.claude.rawValue,
                                                  name: AgentGuideSkill.agentName))]
    case let .failure(e):
      direct = false
      card = nil
      guidePrompt = nil
      phase = .compose
      // To samo zdanie stoi już pod polem (np. cudze ustawienia folderu): bez powtórzenia.
      notice = e.text == guide?.warning ? nil : e.text
      return [.log("plus.guide failed")]
    }
  }

  /// Wynik uruchomienia: sukces zamyka pole albo kartę (agent pojawi się na liście), błąd = jedno zdanie na karcie,
  /// a przy starcie prosto z pola — pod polem z tekstem do poprawienia. `automationDenied`: usługa rozpoznała odmowę
  /// sterowania Terminalem (`CommanderClient.automationDenied`); tylko wtedy pole przewodnika mówi o Automation.
  public mutating func started(token t: Int, _ r: Result<SpawnReply, CommanderFailure>,
                               automationDenied: Bool = false) -> [WidgetPlusEffect] {
    guard open, phase == .starting, t == token else { return [] }
    switch r {
    case .success:
      reset()
      return [.log("plus.started ok")]
    case let .failure(e):
      if direct {
        direct = false
        card = nil
        phase = .compose
        guidePrompt = nil
        notice = guide != nil && automationDenied ? WidgetPlusCopy.guideTerminal : BubbleModel.spawnText(e)
      } else {
        phase = .card
        card?.error = BubbleModel.spawnText(e)
      }
      return [.log("plus.started error=\(BubbleModel.code(e))")]
    }
  }

  /// „Cancel”, Esc albo drugi klik w „+”: zamyka bez uruchamiania; trwające przygotowanie jest przerywane.
  /// W trakcie uruchamiania (żądanie już poszło) nic nie robi.
  public mutating func cancel() -> [WidgetPlusEffect] {
    guard open, phase != .starting else { return [] }
    let wasPreparing = phase == .preparing
    reset()
    return (wasPreparing ? [.cancelPrepare] : []) + [.log("plus.cancel")]
  }

  /// Usługa przestała odpowiadać: całość znika bez uruchamiania.
  public mutating func linkLost() -> [WidgetPlusEffect] {
    guard open else { return [] }
    let wasPreparing = phase == .preparing
    reset()
    return wasPreparing ? [.cancelPrepare] : []
  }

  private mutating func reset() {
    // Po polu przewodnika wraca folder zwykłego pola sprzed niego (także po udanym starcie przewodnika).
    if guide != nil {
      folder = folderBeforeGuide ?? usualDefault()
      folderChosen = chosenBeforeGuide && folderBeforeGuide != nil
      folderBeforeGuide = nil
    }
    open = false
    phase = .compose
    pendingProject = nil
    draft = ""
    card = nil
    editing = false
    direct = false
    notice = nil
    expanded = false
    guide = nil
    guidePrompt = nil
    token += 1
  }

  // MARK: krótki tytuł

  /// Krótki tytuł karty: zdanie superagenta (najwyżej 3 słowa), inaczej reguła bez modelu: pierwsze znaczące słowo
  /// zadania („Write the changelog entry…” → „Changelog”).
  public static func shortTitle(reply: String?, prompt: String) -> String {
    let clean = (reply ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
      .trimmingCharacters(in: CharacterSet(charactersIn: " .:;,!?\"'"))
    let words = clean.split(separator: " ")
    if !clean.isEmpty, clean != "New agent", words.count <= 3, clean.count <= WidgetPlusLayout.titleChars,
       !clean.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
      return clean
    }
    let skip: Set<String> = ["write", "fix", "add", "update", "make", "create", "please", "the", "a", "an", "for", "to",
                             "and", "of", "in", "on", "new", "check", "review", "help", "me", "with", "let's", "lets",
                             "can", "you", "could", "should", "now", "then", "this", "that", "it"]
    let pick = prompt.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "'" })
      .map(String.init).first { !skip.contains($0.lowercased()) && $0.count > 1 }
    guard let w = pick else { return "Task" }
    let t = String(w.prefix(WidgetPlusLayout.titleChars))
    return t.prefix(1).uppercased() + t.dropFirst()
  }
}
