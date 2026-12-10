// Skrót „Look” (autopilot etap 1, projekt §4 „Skrót ⌥V”): rejestracja globalnego skrótu przez Carbon
// `RegisterEventHotKey` (bez zgody na monitorowanie wejścia) i sprawdzenie, jaki znak ta kombinacja wpisuje na
// bieżącym układzie klawiatury (`UCKeyTranslate` na `kTISPropertyUnicodeKeyLayoutData`, bez wciskania klawiszy).
// Sonda 17.11 (raport GLAUKA-AUTOPILOT-sondy-app): na „Polski Pro” (i Polish, US) ⌥V wpisuje √, nie „ — rejestracja
// zabiera ten znak wszystkim programom, więc `register` zwraca zdanie do pokazania raz (`GlaukaHotkey.takesCharacterSentence`). Wpięcie akcji (pętla „patrz” po zrzucie) przychodzi
// z pakietem zrzutu; do tego czasu aplikacja niczego nie rejestruje, a Ustawienia pokazują tylko wybór i ostrzeżenie.
// Wątek główny.
import Carbon
import MOCore

// Galeria 1A (projekt §3): jeden rejestrator, dwa uchwyty — `id` 1 = Look (⌥V), `id` 2 = pokaż/schowaj (⌥G).
// Handler rozróżnia po `id`, nie tylko po podpisie, żeby jeden klawisz nie odpalał obu akcji.
final class GlaukaHotkeyRegistrar {
  private var ref: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private(set) var current: GlaukaHotkey?
  /// Numer uchwytu tego rejestratora (`GlaukaHotkey.lookId` albo `toggleId`).
  let id: UInt32
  var onPressed: (() -> Void)?

  init(id: UInt32 = GlaukaHotkey.lookId) { self.id = id }
  /// Podpis skrótu Glauki w zdarzeniach Carbon („GLKA”).
  static let signature: OSType = 0x474C_4B41

  deinit {
    unregister()
    if let h = handler { RemoveEventHandler(h) }
  }

  /// Znak, który kombinacja wpisuje na bieżącym układzie (nil = nic albo nie da się odczytać układu).
  static func typedCharacter(for hk: GlaukaHotkey) -> String? {
    guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let raw = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    var dead: UInt32 = 0
    var chars = [UniChar](repeating: 0, count: 4)
    var len = 0
    // Modyfikatory UCKeyTranslate: (maska Carbon >> 8) & 0xFF.
    let mods = (hk.carbonModifiers >> 8) & 0xFF
    let status = data.withUnsafeBytes { buf -> OSStatus in
      guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
      return UCKeyTranslate(layout, UInt16(hk.keyCode), UInt16(kUCKeyActionDown), mods, UInt32(LMGetKbdType()),
                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &len, &chars)
    }
    guard status == noErr, len > 0 else { return nil }
    return String(utf16CodeUnits: chars, count: len)
  }

  /// Rejestruje skrót (poprzedni zdejmuje). nil = wyłączony.
  @discardableResult
  func register(_ hk: GlaukaHotkey?) -> GlaukaHotkeyStatus {
    unregister()
    guard let hk else { return .off }
    if handler == nil {
      var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      let me = Unmanaged.passUnretained(self).toOpaque()
      InstallEventHandler(GetApplicationEventTarget(), { _, event, ctx in
        var id = EventHotKeyID()
        GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                          MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard id.signature == GlaukaHotkeyRegistrar.signature, let ctx else { return OSStatus(eventNotHandledErr) }
        let r = Unmanaged<GlaukaHotkeyRegistrar>.fromOpaque(ctx).takeUnretainedValue()
        guard id.id == r.id else { return OSStatus(eventNotHandledErr) }   // uchwyt drugiego skrótu Glauki
        // Skrót Carbon nie przechodzi przez `NSApp.sendEvent` (monitor zdarzeń go nie widzi), a naciska się go zwykle
        // w cudzej aplikacji: jawny gest, okno z niego (np. zgody Glauki) wychodzi na wierzch.
        DispatchQueue.main.async { WindowRegistry.shared.raising(.gesture, source: .hotkey) { r.onPressed?() } }
        return noErr
      }, 1, &spec, me, &handler)
    }
    var out: EventHotKeyRef?
    let st = RegisterEventHotKey(hk.keyCode, hk.carbonModifiers, EventHotKeyID(signature: GlaukaHotkeyRegistrar.signature, id: id),
                                 GetApplicationEventTarget(), 0, &out)
    guard st == noErr, let out else { return .failed(code: st) }
    ref = out
    current = hk
    return .registered(takes: hk.takesCharacterSentence(typed: GlaukaHotkeyRegistrar.typedCharacter(for: hk)))
  }

  func unregister() {
    if let r = ref { UnregisterEventHotKey(r) }
    ref = nil
    current = nil
  }
}
