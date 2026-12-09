// swift-tools-version: 6.0
// moduleONE (D3 v2 §2.4, K0-06): MOCore = logika testowalna (Foundation, CoreGraphics; bez AppKit, WebKit, IOKit),
// moduleONE = aplikacja, MOCoreTests = swift-testing. Wydanie: swift build -c release --arch arm64 --product moduleONE.
// Testy bez Xcode: scripts/test.sh (flagi frameworka Testing z CLT). Zasoby czyta Bundle.main, nie Bundle.module.
import Foundation
import PackageDescription

// Sparkle tylko wtedy, gdy jest vendor/Sparkle-2.10.1 (scripts/fetch-vendor.sh, D4); bez niego build się składa,
// a kod aktualizacji siedzi za #if canImport(Sparkle). Flagi dosłownie z K0-05a. Wykrycie od #filePath, nie od
// katalogu bieżącego. Uwaga: SwiftPM pamięta wynik tego pliku (domyślnie we wspólnej pamięci, także po rm -rf .build),
// więc po pojawieniu się albo zniknięciu vendor/ budować z --manifest-cache none (scripts/build.sh robi to sam).
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let hasSparkle = FileManager.default.fileExists(
  atPath: root.appendingPathComponent("vendor/Sparkle-2.10.1/Sparkle.framework").path)
let sparkleSwift: [SwiftSetting] = hasSparkle ? [.unsafeFlags(["-F", "vendor/Sparkle-2.10.1"])] : []
let sparkleLink: [LinkerSetting] = hasSparkle
  ? [.unsafeFlags(["-F", "vendor/Sparkle-2.10.1", "-framework", "Sparkle"])] : []

let package = Package(
  name: "moduleONE",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "moduleONE", targets: ["moduleONE"])],
  targets: [
    .target(name: "MOCore", swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(
      name: "moduleONE", dependencies: ["MOCore"],
      swiftSettings: [.swiftLanguageMode(.v5)] + sparkleSwift,
      linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])] + sparkleLink),
    // Wzorce JSON demona czytane przez #filePath (R3: api-r3-c1.json, api-r3-c2.json; odczyty usługi z nagranych zdarzeń:
    // api-pytanie-prawdziwe.json), nie zasoby paczki testów.
    .testTarget(name: "MOCoreTests", dependencies: ["MOCore"], exclude: ["Fixtures/api-r3-c1.json", "Fixtures/api-r3-c2.json",
                                                                               "Fixtures/api-pytanie-prawdziwe.json"],
                swiftSettings: [.swiftLanguageMode(.v5)]),
    // Klawisze i wiersze okien aplikacji (cel moduleONE) prawdziwą drogą: NSEvent → klawisz okna → akcja.
    .testTarget(name: "AppTests", dependencies: ["MOCore", "moduleONE"], swiftSettings: [.swiftLanguageMode(.v5)]),
  ]
)
