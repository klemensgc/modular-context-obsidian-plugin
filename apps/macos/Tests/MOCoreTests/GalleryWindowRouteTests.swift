// Odnośniki okna Set Up do galerii i okna warstw: każdy przycisk, którego etykieta nazywa okno, otwiera to okno
// (galeria dla „Open Agent Gallery”, okno warstw na właściwej zakładce dla „See your prompts” i „Open your vault”).
// Przeglądane są wszystkie ekrany Set Up, na których te odnośniki stoją, a nie pojedynczy przypadek.
import Foundation
import Testing
@testable import MOCore

@Suite struct GalleryWindowRouteTests {
  static let expected: [String: GalleryWindowRoute] = [
    HubCopy.openAgentGallery: .gallery,
    HubCopy.seeYourPrompts: .desk(.prompts),
    HubCopy.openYourVault: .desk(.vault),
  ]

  static func screens() -> [HubScreen] {
    let adv = Advisor(id: "first-principles", name: "The Physicist", perspective: "p", kind: "builtin", enabled: true)
    var read = LearnStatus(phase: .read, consented: true)
    read.collection = .init(prompts: 120, projects: 3, from: "2026-01-01T00:00:00Z", to: nil, skippedFiles: 0)
    var learned = LearnStatus(phase: .learned, consented: true)
    learned.learned = .init(prompts: 120, projects: 3, from: "2026-01-01", to: "2026-02-01", topProjects: ["api"], seen: false, notes: [])
    learned.vault = .init(exists: true, topics: 2, preferences: 1, decisions: 1, builtAt: nil, pending: false)
    return [
      AdvisorsStep.make(AdvisorsStepInput()),
      AdvisorsStep.make(AdvisorsStepInput(advisors: [.host, adv])),
      AdvisorsStep.make(AdvisorsStepInput(needsClaude: true)),
      LearnScreen.make(LearnFlow(claude: true, status: read)),
      LearnScreen.make(LearnFlow(claude: false, status: read)),
      LearnScreen.make(LearnFlow(status: learned)),
    ]
  }

  @Test func kazdyOdnosnikDoOknaOtwieraOknoZEtykiety() {
    var seen = Set<String>()
    for s in Self.screens() {
      for b in [s.primary].compactMap({ $0 }) + s.secondary + s.links {
        guard let want = Self.expected[b.label] else { continue }
        seen.insert(b.label)
        #expect(GalleryWindowRoute.of(b.action) == want, "„\(b.label)” na ekranie „\(s.title)”")
      }
    }
    #expect(seen == Set(Self.expected.keys), "każdy z trzech odnośników stoi na którymś ekranie (\(seen.sorted()))")
  }

  @Test func oknoWarstwNigdyBezZakladkiDoradcow() {
    // Zakładka `.agents` okna warstw pokazuje warstwy Glauki; doradcy są w oknie galerii.
    for a: HubAction in [.openGallery, .seePrompts, .openVault] {
      #expect(GalleryWindowRoute.of(a) != .desk(.agents), "\(a)")
    }
    for a: HubAction in [.next, .showGlauka, .openSecrets, .openTerminal, .glaukaSettings] {
      #expect(GalleryWindowRoute.of(a) == nil, "\(a)")
    }
  }
}
