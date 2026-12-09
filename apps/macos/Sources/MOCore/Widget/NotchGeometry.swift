// Geometria widgetu przy wcięciu (WP-DESKTOP DT-3; K0-76, K0-77): z danych ekranu (`frame`, `safeAreaInsets.top`,
// `auxiliaryTopLeftArea`/`auxiliaryTopRightArea`) liczy prostokąt wcięcia i ramki skorupy widgetu w spoczynku
// i po rozwinięciu. Bez AppKit: `WidgetScreenWatcher` w celu aplikacji przepisuje `NSScreen` na `NotchScreenInfo`,
// a ten plik wybiera ekran i liczy ramki (testy na danych z kilku ekranów).
//
// Układ współrzędnych: globalny układ AppKit (początek w lewym dolnym rogu ekranu głównego, y w górę), w punktach.
// Pasy `auxiliaryTop*Area` przyjmujemy w obu możliwych układach (globalnym albo względem `frame` ekranu): na ekranie
// w (0,0) to to samo, dla ekranu wbudowanego poza (0,0) nie zostało zmierzone (DT-zwiad §2.8, unknown), więc
// `normalizedAux` sprawdza, który odczyt mieści się w górnym pasie ekranu.
//
// Wymiary z makiet (Notch): boki pasa 18 pt, uszy 9 pt, promienie
// dolnych rogów 14 / 22 pt. Wysokość pasa NIE jest stałą 32 pt z makiet: wynika z `safeAreaInsets.top` ekranu (na 16″
// w trybie „więcej miejsca” 38 pt).
//
// Skrzydła (WIDGET2): treść po obu stronach wcięcia leży CAŁA poza
// prostokątem wcięcia, z odstępem `notchGap` (10 pt) od jego krawędzi. Wcześniej skorupa miała stałe 376 pt, a prawa
// strona pasa (wyrównana do prawej, bez limitu szerokości) rosła w lewo, pod wcięcie.
//
// Niesymetryczna skorupa (ANIM): skrzydła zajmują minimum miejsca i rosną z treścią; lewe i prawe skrzydło mają NIEZALEŻNE szerokości z własnej treści. W spoczynku lewa krawędź skorupy =
// `notch.minX − (notchGap + lewe + bandPadding)`, prawa = `notch.maxX + notchGap + prawe + bandPadding`; puste skrzydło
// nie rezerwuje miejsca (`wingMinWidth` 0). MINIMAL-A (16.11, §2.2): rozwinięta skorupa ma TE SAME krawędzie boczne
// co pas w spoczynku (skorupa nie drga na boki), najmniej 400 pt; promień 14 w obu stanach; sufit 240 pt z pasem.
// Panel (okno) ma stałą szerokość z zapasem na skrzydła (`panelWingReserve`), wyśrodkowaną na wcięciu: skorupa
// zmienia szerokość płynnie WEWNĄTRZ okna (SwiftUI), a okno nie skacze przy każdej zmianie skrzydeł; przezroczysta
// reszta okna przepuszcza kliknięcia (`shellContains`, `NotchPanel.updateMouse`).
import CoreGraphics

/// Dane jednego ekranu potrzebne widgetowi (odpis `NSScreen` bez AppKit).
public struct NotchScreenInfo: Equatable, Sendable {
  /// `CGDirectDisplayID` (0 = nieznany); tylko do rozpoznania tego samego ekranu po zmianie konfiguracji.
  public var displayID: UInt32
  /// `CGDisplayIsBuiltin`.
  public var isBuiltin: Bool
  public var frame: CGRect
  /// `safeAreaInsets.top` (0 = ekran bez wcięcia albo tryb „poniżej kamery”).
  public var safeAreaTop: CGFloat
  public var auxiliaryTopLeft: CGRect?
  public var auxiliaryTopRight: CGRect?
  /// Wysokość paska menu na tym ekranie (`frame.maxY − visibleFrame.maxY`; 0 = nieznana albo ukryty pasek). Tylko dla
  /// pasa zastępczego na ekranie bez wcięcia.
  public var menuBarHeight: CGFloat

  public init(displayID: UInt32 = 0, isBuiltin: Bool, frame: CGRect, safeAreaTop: CGFloat,
              auxiliaryTopLeft: CGRect?, auxiliaryTopRight: CGRect?, menuBarHeight: CGFloat = 0) {
    self.displayID = displayID
    self.isBuiltin = isBuiltin
    self.frame = frame
    self.safeAreaTop = safeAreaTop
    self.auxiliaryTopLeft = auxiliaryTopLeft
    self.auxiliaryTopRight = auxiliaryTopRight
    self.menuBarHeight = menuBarHeight
  }
}

/// Stałe wyglądu skorupy (makiety 14.11). Jedno miejsce: DT-6 rysuje widok z tych samych liczb.
public struct NotchMetrics: Equatable, Sendable {
  /// Najmniejsza szerokość rozwiniętej skorupy: 360 pt, jak powierzchnie. Szerszy pas zostaje szeroki: rozwinięta
  /// skorupa ma te same krawędzie boczne co pas w spoczynku, także w widoku wszystkich agentów i przy rozłożonej karcie.
  public var expandedWidth: CGFloat = 360
  /// Wcięcie poziome pasa od zewnętrznej krawędzi skorupy (`.band{padding:0 18px}`).
  public var bandPadding: CGFloat = 18
  /// Najmniejszy odstęp treści skrzydła od krawędzi fizycznego wcięcia (WIDGET2: ≥ 10 pt).
  public var notchGap: CGFloat = 10
  /// Najmniejsza szerokość skrzydła: 0 — puste skrzydło nie rezerwuje miejsca.
  public var wingMinWidth: CGFloat = 0
  /// Zapas okna panelu na każde skrzydło (pt): okno ma stałą szerokość, a skorupa zmienia się w nim płynnie. Szersza
  /// treść (rzadko: długa liczba + 3 alarmy) poszerza okno.
  public var panelWingReserve: CGFloat = 120
  /// „Uszy” łączące skorupę z paskiem menu (`.fl`/`.fr`: 9 pt poza skorupą).
  public var ear: CGFloat = 9
  /// Promień dolnych rogów: 14 pt w spoczynku i po rozwinięciu (MINIMAL-A §2.2; rozwinięty był 22 pt).
  public var restingRadius: CGFloat = 14
  public var expandedRadius: CGFloat = 14
  /// Sufit całej skorupy razem z pasem; miara prawej powierzchni.
  public var shellCeiling: CGFloat = 240
  /// Sufit skorupy z listą albo kartą (`WidgetLineLayout.listCeiling`, najwyżej 80 % ekranu).
  public var listCeiling: CGFloat = WidgetLineLayout.listCeiling
  /// Domyślna wysokość treści pod pasem w stanie rozwiniętym (focus + „kto czeka” + Glauka/mikrofon w makiecie);
  /// widok DT-6 podaje własną wysokość treści do `expandedShell(bodyHeight:)`.
  public var defaultBodyHeight: CGFloat = 167
  /// Margines od krawędzi ekranu, którego skorupa nie przekracza.
  public var screenMargin: CGFloat = 8

  public init() {}
}

/// Skorupa narysowana i ramka dla postaci Glauki (`NotchGeometry.shellFrames`).
public struct NotchShellFrames: Equatable, Sendable {
  public let shell: CGRect
  public let figure: CGRect
}

/// Wcięcie wybranego ekranu i ramki skorupy widgetu (globalny układ AppKit).
public struct NotchGeometry: Equatable, Sendable {
  public let screen: NotchScreenInfo
  /// Prostokąt samego wcięcia (kamera): od prawej krawędzi lewego pasa do lewej krawędzi prawego, wysokość
  /// `safeAreaInsets.top`, przyklejony do górnej krawędzi ekranu.
  public let notch: CGRect
  public let metrics: NotchMetrics
  /// Pas zastępczy na ekranie bez wcięcia: „wcięcie” o szerokości 0 na środku górnej krawędzi, wysokość
  /// = pasek menu. Skrzydła stykają się na środku (odstęp `2 × notchGap`), reszta geometrii bez zmian.
  public let isVirtual: Bool

  /// Wysokość pasa widgetu = wysokość wcięcia (`safeAreaInsets.top`), nie stała z makiety.
  public var bandHeight: CGFloat { notch.height }

  /// Wysokość pasa zastępczego, gdy ekran nie podał wysokości paska menu (ukryty pasek, brak odczytu).
  public static let fallbackBandHeight: CGFloat = 24

  /// Liczy geometrię; nil, gdy ekran nie ma wcięcia albo jego dane są niespójne (wtedy `virtual(screen:)`).
  public init?(screen: NotchScreenInfo, metrics: NotchMetrics = NotchMetrics()) {
    guard let notch = NotchGeometry.notchRect(screen) else { return nil }
    self.screen = screen
    self.notch = notch
    self.metrics = metrics
    self.isVirtual = false
  }

  private init(screen: NotchScreenInfo, notch: CGRect, metrics: NotchMetrics) {
    self.screen = screen
    self.notch = notch
    self.metrics = metrics
    self.isVirtual = true
  }

  /// Pas zastępczy u góry na środku ekranu bez wcięcia: widget działa tak samo, tylko nie chowa się
  /// obok wcięcia. Wysokość = pasek menu ekranu (między 18 a 1/4 wysokości ekranu), inaczej `fallbackBandHeight`.
  /// nil tylko dla ekranu o zerowym rozmiarze.
  public static func virtual(screen: NotchScreenInfo, metrics: NotchMetrics = NotchMetrics()) -> NotchGeometry? {
    let f = screen.frame
    guard f.width > 0, f.height > 0 else { return nil }
    let mb = screen.menuBarHeight
    let h = (mb >= 18 && mb < f.height / 4) ? mb : fallbackBandHeight
    return NotchGeometry(screen: screen, notch: CGRect(x: f.midX, y: f.maxY - h, width: 0, height: h), metrics: metrics)
  }

  /// Prostokąt wcięcia albo nil (brak `safeAreaInsets.top`, brak któregoś pasa, wcięcie ujemne lub absurdalnie szerokie).
  public static func notchRect(_ s: NotchScreenInfo) -> CGRect? {
    let f = s.frame
    guard s.safeAreaTop > 0, s.safeAreaTop < f.height / 4, f.width > 0, f.height > 0,
          let rawL = s.auxiliaryTopLeft, let rawR = s.auxiliaryTopRight,
          let l = normalizedAux(rawL, in: f), let r = normalizedAux(rawR, in: f) else { return nil }
    let minX = l.maxX, maxX = r.minX
    let width = maxX - minX
    // Wcięcie leży między pasami i zajmuje mniej niż połowę szerokości ekranu (realnie ok. 10–15 %).
    guard width >= 1, width < f.width / 2, minX > f.minX, maxX < f.maxX else { return nil }
    return CGRect(x: minX, y: f.maxY - s.safeAreaTop, width: width, height: s.safeAreaTop)
  }

  /// Pas `auxiliaryTop*Area` w układzie globalnym: jeśli prostokąt mieści się w górnej części ekranu, jest już
  /// globalny; jeśli nie, a mieści się po przesunięciu o `frame.origin`, był względny. Inaczej nil.
  static func normalizedAux(_ a: CGRect, in f: CGRect) -> CGRect? {
    guard a.width > 0, a.height > 0 else { return nil }
    if fitsTop(a, f) { return a }
    let shifted = a.offsetBy(dx: f.minX, dy: f.minY)
    return fitsTop(shifted, f) ? shifted : nil
  }

  private static func fitsTop(_ a: CGRect, _ f: CGRect) -> Bool {
    let eps: CGFloat = 0.5
    return a.minX >= f.minX - eps && a.maxX <= f.maxX + eps && a.maxY <= f.maxY + eps && a.maxY >= f.maxY - eps
      && a.minY >= f.minY - eps
  }

  // MARK: ramki skorupy

  /// Szerokość skrzydła po dolnym limicie (`wingMinWidth`).
  public func wingWidth(_ wing: CGFloat) -> CGFloat { max(metrics.wingMinWidth, wing) }

  /// Szerokość skorupy w spoczynku: wcięcie + po każdej stronie (odstęp + skrzydło + bok pasa).
  public func restingWidth(left: CGFloat, right: CGFloat) -> CGFloat {
    notch.width + 2 * (metrics.notchGap + metrics.bandPadding) + wingWidth(left) + wingWidth(right)
  }

  /// Symetryczny skrót (oba skrzydła tej samej szerokości).
  public func restingWidth(wing: CGFloat) -> CGFloat { restingWidth(left: wing, right: wing) }

  /// Krawędzie rozwiniętej skorupy jako odległości od środka wcięcia (MINIMAL-A §2.2): te same co pas w spoczynku,
  /// gdy pas ma ≥ `metrics.expandedWidth` (360 pt). Węższy pas rośnie do 360: brakujące punkty dostaje najpierw
  /// krótsza strona, aż strony się zrównają, resztę dzielimy po równo. Żadna krawędź nie przesuwa się do środka.
  public func expandedHalves(left: CGFloat, right: CGFloat) -> (left: CGFloat, right: CGFloat) {
    var l = notch.width / 2 + metrics.notchGap + wingWidth(left) + metrics.bandPadding
    var r = notch.width / 2 + metrics.notchGap + wingWidth(right) + metrics.bandPadding
    var deficit = metrics.expandedWidth - (l + r)
    guard deficit > 0 else { return (l, r) }
    let even = min(deficit, abs(l - r))
    if l < r { l += even } else { r += even }
    deficit -= even
    l += deficit / 2
    r += deficit / 2
    return (l, r)
  }

  /// Szerokość rozwiniętej skorupy: pas spoczynku, nie mniej niż 360 pt.
  public func expandedWidth(left: CGFloat, right: CGFloat) -> CGFloat {
    let h = expandedHalves(left: left, right: right)
    return h.left + h.right
  }

  public func expandedWidth(wing: CGFloat) -> CGFloat { expandedWidth(left: wing, right: wing) }

  /// Spoczynek z pustymi skrzydłami.
  public var restingWidth: CGFloat { restingWidth(left: 0, right: 0) }
  public var expandedWidth: CGFloat { expandedWidth(left: 0, right: 0) }
  public var restingShell: CGRect { restingShell(left: 0, right: 0) }

  /// Skorupa w spoczynku (sam pas, przyklejony do górnej krawędzi), NIESYMETRYCZNA: każde skrzydło od swojej strony
  /// wcięcia. Przesunięta tylko wtedy, gdy wyszłaby poza ekran.
  public func restingShell(left: CGFloat, right: CGFloat) -> CGRect {
    let minX = notch.minX - (metrics.notchGap + wingWidth(left) + metrics.bandPadding)
    return place(minX: minX, width: restingWidth(left: left, right: right), height: bandHeight)
  }

  public func restingShell(wing: CGFloat) -> CGRect { restingShell(left: wing, right: wing) }

  /// Skorupa rozwinięta: pas + treść (`bodyHeight`, domyślnie z makiety), krawędzie z `expandedHalves`; całość nie
  /// wyższa niż sufit listy (`listCeiling`, najwyżej 80 % wysokości ekranu).
  public func expandedShell(bodyHeight: CGFloat? = nil, left: CGFloat, right: CGFloat) -> CGRect {
    let body = min(max(0, bodyHeight ?? metrics.defaultBodyHeight), maxBodyHeight)
    let h = expandedHalves(left: left, right: right)
    return place(minX: notch.midX - h.left, width: h.left + h.right, height: bandHeight + body)
  }

  /// Najwyższa treść pod pasem: sufit listy (`listCeiling`, najwyżej 80 % ekranu) minus pas.
  public var maxBodyHeight: CGFloat {
    max(0, min(metrics.listCeiling, WidgetLineLayout.ceiling(screenHeight: screen.frame.height)) - bandHeight)
  }

  public func expandedShell(bodyHeight: CGFloat? = nil, wing: CGFloat = 0) -> CGRect {
    expandedShell(bodyHeight: bodyHeight, left: wing, right: wing)
  }

  /// Ramka skorupy dla postaci Glauki (`WidgetController.onShellFrame`): skorupa poszerzona do krawędzi, do których
  /// rozwija się po najechaniu (pas węższy od 360 pt rośnie na boki). Dom postaci (`GlaukaFloatPlacement.home`) liczony
  /// od tej ramki stoi obok rozwiniętej skorupy, więc rozwinięcie nie spycha postaci w dół. Wysokość = skorupa.
  public func figureShell(_ shell: CGRect, left: CGFloat, right: CGFloat) -> CGRect {
    let reach = expandedShell(bodyHeight: 0, left: left, right: right)
    let minX = min(shell.minX, reach.minX), maxX = max(shell.maxX, reach.maxX)
    return CGRect(x: minX, y: shell.minY, width: maxX - minX, height: shell.height)
  }

  /// Ramki widgetu z jednego miejsca (`WidgetController.applyFrame`): `shell` = skorupa narysowana (panel, pole
  /// kliknięcia), `figure` = ramka podawana postaci Glauki (`onShellFrame`), z której kontroler postaci liczy dom, cel
  /// upuszczenia i strefę omijania (`GlaukaWidgetZone`). W spoczynku i po rozwinięciu `figure` ma te same krawędzie
  /// boczne, więc postać stoi w tym samym miejscu.
  public func shellFrames(expanded: Bool, bodyHeight: CGFloat, left: CGFloat, right: CGFloat) -> NotchShellFrames {
    let shell = expanded ? expandedShell(bodyHeight: bodyHeight, left: left, right: right)
      : restingShell(left: left, right: right)
    return NotchShellFrames(shell: shell, figure: figureShell(shell, left: left, right: right))
  }

  /// Ramka panelu: stała szerokość z zapasem na skrzydła (`panelWingReserve`), wyśrodkowana na wcięciu, z uszami;
  /// szersza tylko wtedy, gdy skorupa + uszy się nie mieszczą. Wysokość = skorupa (rozwinięcie rośnie w dół).
  public func panelFrame(forShell s: CGRect) -> CGRect {
    let f = screen.frame
    let reserve = notch.width / 2 + metrics.notchGap + metrics.panelWingReserve + metrics.bandPadding
    let half = max(reserve, notch.midX - s.minX, s.maxX - notch.midX) + metrics.ear
    var x = notch.midX - half
    let w = min(2 * half, f.width)
    x = min(max(x, f.minX), f.maxX - w)
    return CGRect(x: x, y: s.minY, width: w, height: s.height)
  }

  /// Ramka o szerokości `width`, lewą krawędzią w `minX`, przyklejona do góry ekranu; przesunięta w granice ekranu
  /// (margines + ucho), wcięcie zawsze zostaje pod skorupą.
  private func place(minX: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
    let f = screen.frame
    let w = min(width, f.width - 2 * (metrics.screenMargin + metrics.ear))
    let x = min(max(minX, f.minX + metrics.screenMargin + metrics.ear), f.maxX - metrics.screenMargin - metrics.ear - w)
    let h = min(height, f.height)
    return CGRect(x: x, y: f.maxY - h, width: w, height: h)
  }

  /// Odległość górnej krawędzi prostokąta od górnej krawędzi ekranu (0 = skorupa zaczyna się na samej górze ekranu,
  /// wcięcie zlewa się ze skorupą). Ramki liczone z `screen.frame`, nigdy z `visibleFrame` (ten kończy się pod paskiem
  /// menu, czyli dokładnie tam, gdzie wcięcia już nie ma — błąd 14.11).
  public func topInset(of r: CGRect) -> CGFloat { screen.frame.maxY - r.maxY }

  /// Czy punkt (układ ekranu) trafia w korpus skorupy: prostokąt bez obszarów poza łukami dolnych rogów. Wszystko
  /// inne w ramce panelu (uszy, zapas na czas zwijania, rogi) przepuszcza kliknięcia do paska menu pod spodem.
  public static func shellContains(_ p: CGPoint, shell s: CGRect, radius: CGFloat) -> Bool {
    guard s.width > 0, s.height > 0, p.x >= s.minX, p.x <= s.maxX, p.y >= s.minY, p.y <= s.maxY else { return false }
    let r = max(0, min(radius, s.width / 2, s.height))
    guard r > 0, p.y < s.minY + r else { return true }
    let cx: CGFloat
    if p.x < s.minX + r { cx = s.minX + r } else if p.x > s.maxX - r { cx = s.maxX - r } else { return true }
    let dx = p.x - cx, dy = p.y - (s.minY + r)
    return dx * dx + dy * dy <= r * r
  }

  /// Prostokąt z globalnego układu AppKit (y w górę od dołu ekranu głównego) w układ Quartz/`CGWindowList`
  /// (y w dół od góry ekranu głównego). `primaryHeight` = wysokość `NSScreen.screens[0].frame`. Do pomiaru okna
  /// na żywo (uprząż `NOTCH-pozycja`) i testów.
  public static func quartzRect(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
    CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
  }

  /// Skrzydła pasa (układ ekranu): lewe od wewnętrznej krawędzi lewego boku pasa, prawe do wewnętrznej krawędzi
  /// prawego; szerokości `wingWidth(left)`, `wingWidth(right)`. W spoczynku strefa kończy się dokładnie `notchGap`
  /// przed wcięciem; w rozwiniętej (szerszej, wyśrodkowanej) skorupie dalej od wcięcia.
  public func wingZones(inShell s: CGRect, left: CGFloat, right: CGFloat) -> (left: CGRect, right: CGRect) {
    let y = s.maxY - bandHeight
    let (lw, rw) = (wingWidth(left), wingWidth(right))
    let l = CGRect(x: s.minX + metrics.bandPadding, y: y, width: lw, height: bandHeight)
    let r = CGRect(x: s.maxX - metrics.bandPadding - rw, y: y, width: rw, height: bandHeight)
    return (l, r)
  }

  public func wingZones(inShell s: CGRect, wing: CGFloat) -> (left: CGRect, right: CGRect) {
    wingZones(inShell: s, left: wing, right: wing)
  }

  /// Skrzydła pasa przyklejone do WCIĘCIA, nie do skorupy (R2, D1: „elementy pasa nie zmieniają pozycji przy
  /// rozwinięciu — skorupa rośnie wokół nich”): lewe kończy się `notchGap` przed wcięciem, prawe zaczyna `notchGap`
  /// za nim, w spoczynku i po rozwinięciu w tych samych punktach ekranu. W spoczynku = `wingZones(inShell:
  /// restingShell(...))`; rozwinięta skorupa (≥ pas) zawsze je obejmuje.
  public func wingAnchors(left: CGFloat, right: CGFloat) -> (left: CGRect, right: CGRect) {
    let y = screen.frame.maxY - bandHeight
    let (lw, rw) = (wingWidth(left), wingWidth(right))
    return (CGRect(x: notch.minX - metrics.notchGap - lw, y: y, width: lw, height: bandHeight),
            CGRect(x: notch.maxX + metrics.notchGap, y: y, width: rw, height: bandHeight))
  }
}

/// Wybór ekranu widgetu. najpierw ekran wbudowany z wcięciem; bez niego pas
/// zastępczy u góry na środku — na ekranie wbudowanym bez wcięcia, a bez ekranu wbudowanego (zamknięta klapa, Mac
/// stacjonarny) na pierwszym ekranie z listy (`NSScreen.screens[0]` = ekran z paskiem menu), który nie jest małym
/// ekranem modułu (`minVirtualWidth`). Brak widgetu tylko bez żadnego ekranu.
public enum NotchScreenPick {
  /// Najmniejsza szerokość ekranu dla pasa zastępczego: ekran moduleONE (800×800) nigdy nie dostaje widgetu.
  public static let minVirtualWidth: CGFloat = 1024

  /// Ekran z prawdziwym wcięciem: pierwszy wbudowany, dla którego da się policzyć wcięcie. Zewnętrzny monitor nigdy,
  /// nawet gdyby zgłosił `safeAreaInsets`.
  public static func chooseNotch(_ screens: [NotchScreenInfo], metrics: NotchMetrics = NotchMetrics()) -> NotchGeometry? {
    for s in screens where s.isBuiltin {
      if let g = NotchGeometry(screen: s, metrics: metrics) { return g }
    }
    return nil
  }

  /// Geometria widgetu: wcięcie, a bez niego pas zastępczy.
  public static func choose(_ screens: [NotchScreenInfo], metrics: NotchMetrics = NotchMetrics()) -> NotchGeometry? {
    if let g = chooseNotch(screens, metrics: metrics) { return g }
    let candidate = screens.first(where: \.isBuiltin) ?? screens.first(where: { $0.frame.width >= minVirtualWidth })
    return candidate.flatMap { NotchGeometry.virtual(screen: $0, metrics: metrics) }
  }

  /// Dlaczego nie ma prawdziwego wcięcia (log i zdanie informacyjne; widget i tak działa na pasie zastępczym).
  public enum Absence: String, Sendable { case noBuiltin = "no-builtin", noNotch = "no-notch" }

  public static func absence(_ screens: [NotchScreenInfo]) -> Absence? {
    if chooseNotch(screens) != nil { return nil }
    return screens.contains(where: \.isBuiltin) ? .noNotch : .noBuiltin
  }
}

/// Poziom okna widgetu (NOTCH-pozycja, 14.11). Skorupa zaczyna się na y = 0 ekranu, czyli w pasie menu: okno musi
/// leżeć NAD paskiem menu (`kCGMainMenuWindowLevel` 24) i ikonami paska (`kCGStatusWindowLevel` 25), inaczej pasek
/// menu je przykrywa, a AppKit spycha ramkę pod pasek (stąd skorupa „pod wcięciem” na y = 39).
/// Pod rozwijanymi menu (`kCGPopUpMenuWindowLevel` 101) i monitami systemu, więc otwarte menu aplikacji i ikon paska
/// rysują się nad skorupą.
public enum NotchWindowLevel {
  /// `mainMenu + 3` = 27 (DT-zwiad §2.8).
  public static var panel: Int { Int(CGWindowLevelForKey(.mainMenuWindow)) + 3 }
  /// Najniższy poziom, przy którym skorupa jest nad ikonami paska menu.
  public static var minimum: Int { Int(CGWindowLevelForKey(.statusWindow)) + 1 }
  /// Rozwijane menu (paska i aplikacji) — widget musi zostać pod nimi.
  public static var popUpMenu: Int { Int(CGWindowLevelForKey(.popUpMenuWindow)) }
}
