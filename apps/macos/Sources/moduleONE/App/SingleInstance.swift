// Jedna instancja aplikacji (D3 v2 §3.1 pkt 2, §11.1; WP2-07): `flock` na `~/Library/Application Support/moduleONE/
// app.lock` (`DockPaths.appLock`, niezależnie od `MC_DOCK_DIR` — dwie kopie z różnymi katalogami i tak przejęłyby ten
// sam dotyk). Zastępuje `/tmp/ekranik.lock`. Zajęta blokada → aktywacja działającej kopii i `exit(0)`. Deskryptor
// z `O_CLOEXEC`, więc demon, powłoka logowania i proces `Relaunch` jej nie dziedziczą; zwalnia ją jawnie `Relaunch`
// (przed uruchomieniem nowej kopii, K0-30), a w każdym innym przypadku jądro przy wyjściu procesu. W pliku pid
// (diagnostyka Stanu). Tylko wątek główny.
import Cocoa
import MOCore

enum SingleInstance {
  enum Outcome: Equatable {
    case acquired
    /// Inna kopia trzyma blokadę.
    case busy
    /// Nie da się utworzyć albo zablokować pliku (klasa `errno`) — start bez blokady, z wpisem w logu.
    case unavailable(String)
  }

  private static var fd: Int32 = -1

  static var isHeld: Bool { fd >= 0 }

  static func acquire(path: String = AppConfig.paths.appLock) -> Outcome {
    if fd >= 0 { return .acquired }
    let dir = (path as NSString).deletingLastPathComponent
    do {
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
    } catch { return .unavailable("mkdir") }
    let f = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard f >= 0 else { return .unavailable("open errno=\(errno)") }
    if flock(f, LOCK_EX | LOCK_NB) != 0 {
      let e = errno
      close(f)
      return e == EWOULDBLOCK ? .busy : .unavailable("flock errno=\(e)")
    }
    fd = f
    let pid = Array("\(getpid())\n".utf8)
    _ = ftruncate(f, 0)
    _ = pid.withUnsafeBytes { pwrite(f, $0.baseAddress, $0.count, 0) }
    return .acquired
  }

  /// Zwolnienie blokady (Relaunch: przed uruchomieniem nowej kopii). Plik zostaje.
  static func release() {
    guard fd >= 0 else { return }
    _ = flock(fd, LOCK_UN)
    close(fd)
    fd = -1
  }

  /// Druga kopia: działająca dostaje aktywację (otwiera swoje okno przez `applicationShouldHandleReopen`, gdy
  /// LaunchServices ją powiadomi), ta kończy się bez żadnych skutków ubocznych.
  static func handOffAndExit() -> Never {
    let me = getpid()
    if let id = Bundle.main.bundleIdentifier,
       let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != me }) {
      log("lifecycle.single-instance zajęte — aktywuję działającą kopię (pid \(other.processIdentifier)) i kończę")
      other.activate(options: [])
    } else {
      log("lifecycle.single-instance zajęte — inna kopia moduleONE już działa, kończę")
    }
    exit(0)
  }
}
