import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Wynik powstaje obok celu w prywatnym katalogu i zastępuje go dopiero po pełnym sukcesie.
public enum AtomicFileOutput {
  public static func replace(at target: URL, build: (URL) throws -> Void) throws {
    let fm = FileManager.default
    let scratch = target.deletingLastPathComponent().appendingPathComponent(".moduleone-output-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: scratch) }
    let staged = scratch.appendingPathComponent(target.lastPathComponent)
    try build(staged)
    let attrs = try fm.attributesOfItem(atPath: staged.path)
    guard attrs[.type] as? FileAttributeType == .typeRegular else {
      throw CocoaError(.fileWriteUnknown)
    }
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
    // Ten sam katalog nadrzędny = ten sam system plików. rename nie usuwa starego celu po błędzie.
    guard rename(staged.path, target.path) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
  }
}
