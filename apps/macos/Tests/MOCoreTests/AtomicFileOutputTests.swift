import Foundation
import Testing
@testable import MOCore

@Suite struct AtomicFileOutputTests {
  private func withFolder(_ body: (URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("atomic-report-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
  }

  @Test func bladEksportuNieKasujePoprzedniegoRaportu() throws {
    try withFolder { dir in
      let target = dir.appendingPathComponent("support.zip")
      try Data("poprzedni raport".utf8).write(to: target)
      do {
        try AtomicFileOutput.replace(at: target) { staged in
          try Data("niepelny wynik".utf8).write(to: staged)
          throw CocoaError(.fileWriteOutOfSpace)
        }
        Issue.record("eksport powinien zgłosić błąd")
      } catch {}
      let content = try String(contentsOf: target, encoding: .utf8)
      #expect(content == "poprzedni raport")
      #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["support.zip"])
    }
  }

  @Test func udanyEksportZastepujeCaloscIChroniPlik() throws {
    try withFolder { dir in
      let target = dir.appendingPathComponent("support.zip")
      try Data("stary".utf8).write(to: target)
      try AtomicFileOutput.replace(at: target) { staged in
        let attrs = try FileManager.default.attributesOfItem(atPath: staged.deletingLastPathComponent().path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        try Data("nowy kompletny".utf8).write(to: staged)
      }
      let content = try String(contentsOf: target, encoding: .utf8)
      #expect(content == "nowy kompletny")
      let attrs = try FileManager.default.attributesOfItem(atPath: target.path)
      #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
  }

  @Test func brakWynikuNieDotykaCelu() throws {
    try withFolder { dir in
      let target = dir.appendingPathComponent("support.zip")
      try Data("stary".utf8).write(to: target)
      do {
        try AtomicFileOutput.replace(at: target) { _ in }
        Issue.record("brak wyniku powinien zgłosić błąd")
      } catch {}
      let content = try String(contentsOf: target, encoding: .utf8)
      #expect(content == "stary")
    }
  }
}
