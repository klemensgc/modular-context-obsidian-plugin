// Dziennik aplikacji poza przebiegiem testów: `log(…)` w procesie testów i w uprzężach kadrów (goła binarka z tymi
// samymi źródłami) pisze tylko na stderr, nigdy do `moduleone-app.log` człowieka. Strażnik pada, gdy kod wywołany
// w testach otworzy plik dziennika.
import Foundation
import Testing
@testable import moduleONE

@Suite("Dziennik aplikacji poza testami")
struct AppLogTargetTests {
  /// Ten proces to przebieg testów: plik dziennika nie powstaje, a `log(…)` z kodu aplikacji go nie otwiera.
  @Test func przebiegTestowNiePiszeDoDziennika() {
    #expect(TestRun.isActive)
    #expect(AppLog.file == nil, "przebieg testów otworzył plik dziennika: \(AppLog.file?.path ?? "")")
    log("app-log-guard probe")
    #expect(AppLog.file == nil)
  }

  /// Reguła: plik pisze wyłącznie aplikacja w bundlu `.app` albo proces z jawnym `MC_DOCK_DIR`, nigdy przebieg testów.
  @Test func regulaZapisu() {
    let app = "/Applications/moduleONE.app"
    #expect(AppLog.writesFile(env: [:], bundlePath: app, testProcess: false))
    #expect(AppLog.writesFile(env: [:], bundlePath: app + "/", testProcess: false))
    #expect(!AppLog.writesFile(env: [:], bundlePath: app, testProcess: true), "przebieg testów nie pisze nawet z bundla")
    // Uprząż kadrów i goła binarka z `.build`: bez pliku.
    #expect(!AppLog.writesFile(env: [:], bundlePath: "/tmp/kadry/build", testProcess: false))
    #expect(!AppLog.writesFile(env: ["MC_DOCK_DIR": "  "], bundlePath: "/tmp/kadry/build", testProcess: false))
    // Jawny katalog tablicy (piaskownica próby): plik w tym katalogu; w przebiegu testów nadal nie.
    #expect(AppLog.writesFile(env: ["MC_DOCK_DIR": "/tmp/piaskownica"], bundlePath: "/tmp/kadry/build", testProcess: false))
    #expect(!AppLog.writesFile(env: ["MC_DOCK_DIR": "/tmp/piaskownica"], bundlePath: app, testProcess: true))
  }
}
