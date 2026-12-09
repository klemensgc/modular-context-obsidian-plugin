// Zdanie perspektywy Glauki w galerii: Glauka pisze prompty, wysyła je zawsze człowiek (nigdy sama).
import Testing
@testable import MOCore

@Suite struct GlaukaHostPerspectiveTests {
  @Test func glaukaNieWysylaSama() {
    #expect(Advisor.host.perspective == "Writes your prompts. You send them.")
    #expect(!Advisor.host.perspective.lowercased().contains("and sends"))
  }
}
