// Tablica widziana przez dotyk, przewijanie i Pulpit (D3 v2 §3.4, WP2-04) zamiast globali `var board` i `Touch.board`
// typu `Board`. Implementuje ModuleBoard (panel na module); wskaźnik wstrzykuje i podmienia ModuleBoardController
// (`Touch.board = …`). `surface: DisplaySurface` i `place(on surface:)` z §3.4 dochodzą z typami transportu w WP2-11
// (MOCore/Display/DisplayLinkState.swift); do tego czasu `place(on:)` dostaje ramkę ekranu modułu w punktach Cocoa.
import CoreGraphics
import WebKit

protocol BoardHost: AnyObject {
  var web: WKWebView { get }
  /// Ramka panelu w punktach ekranu (Compat: ekran modułu).
  var panelFrame: CGRect { get }
  func js(_ source: String)
  func place(on frame: CGRect)
  func hide()
}
