// Sejf: czas startu i rodzic procesu z jądra (`sysctl KERN_PROC_PID`), katalog roboczy (`proc_pidinfo`) oraz czas startu systemu (`kern.boottime`).
// Usługa podaje pid i szacunek startu (`etime`); aplikacja nie ufa temu i czyta sama (kontrakt §3, §5).
import Darwin
import Foundation

public protocol VaultProcReader: AnyObject {
  /// Czas startu procesu (sekundy epoki) albo nil, gdy procesu nie ma.
  func startTime(pid: Int32) -> Int64?
  /// Katalog roboczy procesu albo nil.
  func cwd(pid: Int32) -> String?
  /// `kern.boottime` (sekundy epoki).
  func bootTime() -> Int64
  /// `pid` i jego przodkowie (najbliższy pierwszy, łącznie z `pid`).
  func chain(pid: Int32) -> [Int32]
}

public final class KernelProcReader: VaultProcReader {
  public init() {}

  /// Szlif 3: `sysctl(KERN_PROC_PID)` zamiast `proc_pidinfo` — ten drugi zawodzi dla procesów innego właściciela
  /// (np. `login` roota w oknie Terminala / iTerma), co dawało cichą odmowę 121 i 10 min ciszy poleceniom właściciela.
  static func kinfo(_ pid: Int32) -> kinfo_proc? {
    guard pid > 0 else { return nil }
    var kp = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size >= MemoryLayout<kinfo_proc>.size, kp.kp_proc.p_pid == pid else { return nil }
    return kp
  }

  public func startTime(pid: Int32) -> Int64? {
    guard let kp = Self.kinfo(pid) else { return nil }
    let s = Int64(kp.kp_proc.p_un.__p_starttime.tv_sec)
    return s > 0 ? s : nil
  }

  public func cwd(pid: Int32) -> String? {
    var info = proc_vnodepathinfo()
    let n = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size))
    guard n == Int32(MemoryLayout<proc_vnodepathinfo>.size) else { return nil }
    let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw -> String in
      let b = raw.bindMemory(to: CChar.self)
      return String(cString: b.baseAddress!)
    }
    return path.isEmpty ? nil : path
  }

  public func bootTime() -> Int64 {
    var tv = timeval()
    var size = MemoryLayout<timeval>.size
    var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
    guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
    return Int64(tv.tv_sec)
  }

  public func chain(pid: Int32) -> [Int32] {
    var out: [Int32] = []
    var p = pid
    while p > 1, out.count < 64 {
      out.append(p)
      guard let kp = Self.kinfo(p) else { break }
      p = kp.kp_eproc.e_ppid
    }
    return out
  }
}

public enum VaultPaths {
  /// `path` leży w `root` (granica na separatorze), po `realpath` obu.
  public static func within(_ path: String, root: String, resolve: (String) -> String = VaultPaths.realpath) -> Bool {
    let p = resolve(path), r = resolve(root)
    guard !r.isEmpty, !p.isEmpty else { return false }
    if p == r { return true }
    return p.hasPrefix(r.hasSuffix("/") ? r : r + "/")
  }

  public static func realpath(_ s: String) -> String {
    guard let c = Darwin.realpath(s, nil) else { return s }
    defer { free(c) }
    return String(cString: c)
  }
}
