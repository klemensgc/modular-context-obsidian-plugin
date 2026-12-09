// Fakty o własnym bundlu dla bramki klucza Multiplayera (`MultiplayerKeyGate`, MOCore). Wywołania `Sec*` stoją za
// protokołem `BundleChecking`, więc regułę testuje się na atrapie. Wołać poza wątkiem głównym: sprawdzenie całego
// bundla z zasobami i kodem zagnieżdżonym czyta pliki z dysku.
//   1. bundel `.app` — `Bundle.main.bundleURL`;
//   2. rodzaj podpisu działającego procesu — `SecCodeCopySelf` → informacje podpisu (jak `CodeSignature.current()`);
//   3. `SecStaticCodeCheckValidity` bundla na dysku z wymaganiem wyznaczonym działającego procesu
//      (`SecCodeCopyDesignatedRequirement`), z flagami sprawdzenia kodu zagnieżdżonego i ścisłej walidacji.
import Foundation
import MOCore
import Security

final class SecBundleChecker: BundleChecking {
  func facts() -> BundleFacts {
    let url = Bundle.main.bundleURL
    let inBundle = url.pathExtension.lowercased() == "app"
    guard inBundle else { return BundleFacts(runningFromAppBundle: false, signature: .unsigned, satisfiesDesignatedRequirement: nil) }
    var code: SecCode?
    guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else {
      return BundleFacts(runningFromAppBundle: true, signature: .unsigned, satisfiesDesignatedRequirement: nil)
    }
    let kind = Self.signatureKind(code)
    guard kind == .signed else { return BundleFacts(runningFromAppBundle: true, signature: kind, satisfiesDesignatedRequirement: nil) }
    var running: SecStaticCode?
    var req: SecRequirement?
    guard SecCodeCopyStaticCode(code, SecCSFlags(), &running) == errSecSuccess, let running,
          SecCodeCopyDesignatedRequirement(running, SecCSFlags(), &req) == errSecSuccess, let req else {
      return BundleFacts(runningFromAppBundle: true, signature: kind, satisfiesDesignatedRequirement: nil)
    }
    var onDisk: SecStaticCode?
    guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &onDisk) == errSecSuccess, let onDisk else {
      return BundleFacts(runningFromAppBundle: true, signature: kind, satisfiesDesignatedRequirement: false)
    }
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
    let ok = SecStaticCodeCheckValidity(onDisk, flags, req) == errSecSuccess
    return BundleFacts(runningFromAppBundle: true, signature: kind, satisfiesDesignatedRequirement: ok)
  }

  static func signatureKind(_ code: SecCode) -> BundleSignatureKind {
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return .unsigned }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let d = info as? [String: Any] else { return .unsigned }
    let flags = (d[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
    if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 { return .adhoc }
    return d[kSecCodeInfoIdentifier as String] == nil ? .unsigned : .signed
  }
}
