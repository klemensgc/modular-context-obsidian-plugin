// moduleONE — tablica agentów na ekranie modułu (720×720 px CSS, K0-29) i na Macu, z osadzonym demonem `dockd`.
// Panel tablicy na module: ponad innymi oknami, na każdym biurku, „stacjonarny” (Mission Control i gesty biurek go nie
// ruszają), bez zabierania klawiatury. Dotyk modułu jest czytany na wyłączność z urządzenia HID (macOS nie robi z niego
// kursora) i podawany prosto do strony: stuknięcie = klik, przeciągnięcie jednym palcem = przewijanie z wyhamowaniem.
// Klawiatura Maca trafia do tablicy tylko wtedy, gdy stuknięciem otworzysz pole tekstowe na module (potem wraca).
// Okna innych aplikacji, które macOS postawi na module (pod tablicą są niewidoczne), wracają na główny ekran.
// Użycie: <bundel>/Contents/MacOS/moduleONE [url]   (domyślnie http://127.0.0.1:47823/; kalibracja dotyku w locie:
// ModuleBoardController.enterCalibration(), K0-30)
//
// Ten plik to wyłącznie uruchomienie aplikacji (jedyny kod top-level, D3 v2 §2.2, §3.1); kolejność startu i zamknięcia
// jest w App/AppDelegate.swift. Gdzie co jest:
//   App/AppDelegate.swift                     kroki startu D3 §3.1 (lifecycle.*), zamknięcie z zatrzymaniem demona
//   App/{SingleInstance,AppLocation,Relaunch}.swift   jedna instancja, miejsce aplikacji (K0-02), ponowne uruchomienie
//   App/{MainMenu,StatusMenu}.swift           menu główne, teksty (L10n), „O programie”, menu paska stanu (K0-09)
//   App/{WindowRegistry,WindowPlacement}.swift  polityka aktywacji przy oknach, własne okna na ekranie głównym (K0-30)
//   App/{Log,AppConfig}.swift                 dziennik, adres strony, szerokość 720, plik kalibracji, ścieżki tablicy
//   Board/ModuleBoard.swift                   panel tablicy na module (dawna klasa Board), BoardHost.swift (protokół)
//   Board/BoardKeyboard.swift                 klawiatura Maca dla pól na module
//   Board/ModuleBoardController.swift         tworzenie i podmiana panelu (dawne syncScreen), kalibracja w locie
//   Board/{Panel,BridgeScripts}.swift         panele AppKit, skrypty mostu (bridgeJS, keyboardJS, calibrationHTML)
//   Touch/{TouchInput,ScrollAudit}.swift      dotyk HID na wyłączność, diagnostyka przewijania (SIGUSR1)
//   Evict/Evict.swift                         obce okna z modułu na ekran główny (bez tytułów w logu, K0-32)
//   Display/{ModuleScreen,ModuleDevice}.swift wybór ekranu modułu (K0-30) i odbijacz kursora; przycisk HID, UsbDisplay
//   Daemon/LoginShellEnv.swift                środowisko z powłoki logowania dla demona (K0-03b)
//   Pulpit/*                                  tryb Pulpit (SIGUSR2), bez zmian treści do WP2-21b
//   Sources/MOCore/*                          logika testowalna (nadzorca demona, miejsce aplikacji, Relaunch, kalibracja, …)
import Cocoa

// GLOS: `--import-key <dostawca>` (klucz ze stdin do pęku kluczy) kończy proces przed startem aplikacji.
if let code = KeyImportCLI.runIfRequested(CommandLine.arguments) { exit(code) }

// ODMOWY (16.11): aplikacja otwarta z powłoki agenta nie przekazuje „agentowości” demonowi ani innym procesom potomnym
// (MOCore/Config/AgentEnvironment.swift). Przed czymkolwiek, co uruchamia procesy albo czyta env do dzieci.
do {
  let env = ProcessInfo.processInfo.environment
  let removed = AgentEnvironment.scrub(env: env)
  if let line = AgentEnvironment.logLine(removed: removed, guardVisible: AgentEnvironment.guardVisible(env)) { log(line) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
