// Pochodzenie strony tablicy (D3 v2 §3.3, §3.5, §14.2; WP2-08): `OriginRule` zastępuje `ModuleBoard.isBoard`
// i porównanie w `decidePolicyFor` (main.swift:399–429). Pochodzenie w postaci `WKSecurityOrigin` (port 0 = domyślny),
// adresy, i decyzja nawigacji porównana z regułą `moduleone/v1` na macierzy przypadków (jedyna zamierzona różnica:
// schemat https na hoście i porcie tablicy).
import Foundation
import MOCore
import Testing

private let board = URL(string: "http://127.0.0.1:47823/")!

/// Reguła `moduleone/v1` (ModuleBoard.decidePolicyFor przed WP2-08), dosłownie.
private func v1(_ u: URL?, link: Bool, main: Bool?) -> OriginRule.Navigation {
  if let u, u.host != board.host || u.port != board.port {
    let web = u.scheme == "http" || u.scheme == "https"
    if link || (web && main != false) { return .openExternally }
  }
  return .allow
}

/// `isBoard` z `moduleone/v1` (ModuleBoard.isBoard), dosłownie, na polach `WKSecurityOrigin`.
private func v1Origin(_ proto: String, _ host: String, _ port: Int, page: URL = board) -> Bool {
  proto == page.scheme && host == page.host && (port == (page.port ?? 80) || (page.port == nil && port == 0))
}

@Suite struct OriginRuleTests {
  @Test func pochodzenieTablicy() throws {
    let r = try #require(OriginRule(board: board))
    #expect(r == OriginRule(scheme: "http", host: "127.0.0.1", port: 47823))
    #expect(r.matches(scheme: "http", host: "127.0.0.1", port: 47823))
    #expect(r.matches(scheme: "HTTP", host: "127.0.0.1", port: 47823))
    #expect(!r.matches(scheme: "https", host: "127.0.0.1", port: 47823))
    #expect(!r.matches(scheme: "http", host: "localhost", port: 47823))
    #expect(!r.matches(scheme: "http", host: "127.0.0.1", port: 47824))
    #expect(!r.matches(scheme: "http", host: "127.0.0.1", port: 0))      // 0 = 80 ≠ 47823
    #expect(!r.matches(scheme: "http", host: "127.0.0.1.evil.test", port: 47823))
    #expect(!r.matches(scheme: "file", host: "", port: 0))
  }

  @Test func portDomyslnyJakWKSecurityOrigin() throws {
    let r = try #require(OriginRule(board: URL(string: "http://Example.TEST/x")!))
    #expect(r.port == 80 && r.host == "example.test")
    #expect(r.matches(scheme: "http", host: "example.test", port: 0))
    #expect(r.matches(scheme: "http", host: "EXAMPLE.test", port: 80))
    #expect(!r.matches(scheme: "http", host: "example.test", port: 8080))
    let s = try #require(OriginRule(board: URL(string: "https://example.test/")!))
    #expect(s.port == 443 && s.matches(scheme: "https", host: "example.test", port: 0))
  }

  @Test func bezPochodzenia() {
    #expect(OriginRule(board: URL(string: "file:///tmp/x.html")!) == nil)
    #expect(OriginRule(board: URL(string: "about:blank")!) == nil)
    #expect(OriginRule(board: URL(string: "http:foo")!) == nil)
    #expect(OriginRule(board: URL(string: "data:text/html,x")!) == nil)
  }

  @Test func zgodneZIsBoardZv1() throws {
    let r = try #require(OriginRule(board: board))
    for proto in ["http", "https", "file", "about"] {
      for host in ["127.0.0.1", "localhost", "", "127.0.0.2"] {
        for port in [0, 80, 443, 47823, 47824] {
          #expect(r.matches(scheme: proto, host: host, port: port) == v1Origin(proto, host, port), "\(proto)://\(host):\(port)")
        }
      }
    }
  }

  @Test func adresy() throws {
    let r = try #require(OriginRule(board: board))
    #expect(r.matches(url: URL(string: "http://127.0.0.1:47823/api/agents?monitor=1")!))
    #expect(r.matches(url: URL(string: "http://user@127.0.0.1:47823/")!))
    #expect(!r.matches(url: URL(string: "http://127.0.0.1.evil.test:47823/")!))
    #expect(!r.matches(url: URL(string: "http://127.0.0.1/")!))
    #expect(!r.matches(url: URL(string: "about:blank")!))
    #expect(!r.matches(url: URL(string: "https://example.com/")!))
  }

  @Test func nawigacjaJakWv1() throws {
    let r = try #require(OriginRule(board: board))
    let urls: [URL?] = [nil, "http://127.0.0.1:47823/", "http://127.0.0.1:47823/x?y#z", "https://example.com/a",
                        "http://example.test/", "http://127.0.0.1/", "http://127.0.0.1:47824/", "about:blank",
                        "data:text/html,x", "mailto:a@b.c", "file:///etc/hosts", "http://localhost:47823/"].map { $0.flatMap(URL.init(string:)) }
    for u in urls {
      for link in [false, true] {
        for main in [true, false, nil] as [Bool?] {
          #expect(r.navigation(url: u, linkActivated: link, targetIsMainFrame: main) == v1(u, link: link, main: main),
                  "\(u?.absoluteString ?? "nil") link=\(link) main=\(String(describing: main))")
        }
      }
    }
  }

  @Test func jedynaRoznicaSchematNaPorcieTablicy() throws {
    let r = try #require(OriginRule(board: board))
    let u = URL(string: "https://127.0.0.1:47823/")!
    #expect(v1(u, link: false, main: true) == .allow)                       // v1: host i port zgodne → strona w widoku
    #expect(r.navigation(url: u, linkActivated: false, targetIsMainFrame: true) == .openExternally)
    #expect(r.navigation(url: u, linkActivated: false, targetIsMainFrame: false) == .allow)  // ramka podrzędna — jak v1
  }

  @Test func przykladyDecyzji() throws {
    let r = try #require(OriginRule(board: board))
    #expect(r.navigation(url: board, linkActivated: false, targetIsMainFrame: true) == .allow)
    #expect(r.navigation(url: board, linkActivated: true, targetIsMainFrame: true) == .allow)
    #expect(r.navigation(url: URL(string: "https://example.com/")!, linkActivated: true, targetIsMainFrame: true) == .openExternally)
    #expect(r.navigation(url: URL(string: "https://example.com/")!, linkActivated: false, targetIsMainFrame: true) == .openExternally)
    #expect(r.navigation(url: URL(string: "https://example.com/")!, linkActivated: false, targetIsMainFrame: nil) == .openExternally)
    #expect(r.navigation(url: URL(string: "https://example.com/")!, linkActivated: false, targetIsMainFrame: false) == .allow)
    #expect(r.navigation(url: URL(string: "about:blank")!, linkActivated: false, targetIsMainFrame: true) == .allow)  // kalibracja
  }
}
