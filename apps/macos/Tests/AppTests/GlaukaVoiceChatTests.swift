// Voice to Glauka on the real glue: `WidgetVoice` (microphone model, capsule target, recording id) and
// `GlaukaPetController` (conversation, binding of a recording to the chat it started in, effects). Only the voice bridge
// (microphone and speech engine) and the service poster are stand-ins. Recording A, „New chat”, recording B: only the
// text of B reaches chat B, whichever text arrives first and whether a late text of A comes back as a bridge event or
// straight from `WidgetVoice`.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

/// Voice bridge stand-in: records what the widget asks for; recording events are sent by the test.
private final class Bridge: WidgetVoiceBridge {
  var starts: [String] = []
  var stops: [String] = []
  var cancels: [String] = []
  var gone = 0
  func widgetStart(_ start: VoiceStart) { starts.append(start.rid) }
  func widgetStop(rid: String) { stops.append(rid) }
  func widgetCancel(rid: String) { cancels.append(rid) }
  func widgetGone() { gone += 1 }
}

/// Service stand-in: keeps the body of every question sent to Glauka and never answers (the chat stays „thinking”).
private final class Poster: DaemonPoster, @unchecked Sendable {
  private let lock = NSLock()
  private var bodies: [[String: Any]] = []

  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let b = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    lock.lock()
    bodies.append(b.merging(["_path": path]) { a, _ in a })
    lock.unlock()
  }

  var questions: [[String: Any]] {
    lock.lock()
    defer { lock.unlock() }
    return bodies.filter { $0["_path"] as? String == CommanderRoute.plan.rawValue }
  }
}

@MainActor
@Suite(.serialized)
struct GlaukaVoiceChatTests {
  private let voice = WidgetVoice.shared
  private let pet = GlaukaPetController.shared
  private let bridge = Bridge()
  private let poster = Poster()

  init() {
    voice.bridge = bridge
    pet.client = SuperagentClient(poster: poster)
    pet.wireCapsuleVoice(voice)
    if voice.capsuleTarget { voice.cancelCapsuleRecording() }
    pet.perform(pet.mutateConversation { $0.newChat() })
  }

  /// Click on the owl with „Click starts listening”: the capsule opens and recording starts (second click ends it).
  private func clickOwl() {
    pet.perform(pet.mutateConversation { $0.tapOwl(listen: true) })
  }

  private func newChat() {
    pet.perform(pet.mutateConversation { $0.newChat() })
  }

  private func engineText(_ rid: String, _ text: String) {
    voice.voiceEvent(VoiceHostEvent(rid: rid, which: .ask, event: .text(text, cutAtLimit: false)))
  }

  /// Recording A, New chat (A cancelled, in the given phase), recording B. Returns the ids of A and B and chat B.
  private func recordAThenB(stopABeforeNewChat: Bool) throws -> (a: String, b: String, chatA: String, chatB: String) {
    let chatA = pet.store.conversation.conversationId
    clickOwl()
    #expect(pet.store.conversation.phase == .recording)
    let a = try #require(voice.capsuleRid)
    #expect(bridge.starts.last == a)
    if stopABeforeNewChat {
      clickOwl()
      #expect(pet.store.conversation.phase == .transcribing)
      #expect(bridge.stops.last == a, "second click ends A; the engine is recognising it")
    }
    newChat()
    #expect(bridge.cancels.last == a, "New chat cancels A, also while it is being recognised")
    #expect(voice.capsuleRid == nil)
    let chatB = pet.store.conversation.conversationId
    #expect(chatB != chatA)
    clickOwl()
    #expect(pet.store.conversation.phase == .recording)
    let b = try #require(voice.capsuleRid)
    #expect(b != a)
    return (a, b, chatA, chatB)
  }

  private func expectOnlyB(_ chatB: String) {
    let q = poster.questions
    #expect(q.count == 1)
    #expect(q.first?["message"] as? String == "bravo question")
    #expect(q.first?["conversationId"] as? String == chatB)
    #expect(!q.contains { ($0["message"] as? String)?.contains("alpha") == true })
    #expect(pet.store.conversation.phase == .thinking)
  }

  @Test(arguments: [false, true])
  func lateTextOfAFirstThenB(stopABeforeNewChat: Bool) throws {
    let r = try recordAThenB(stopABeforeNewChat: stopABeforeNewChat)
    // A's text comes late: as a bridge event and straight from `WidgetVoice` with A's recording id.
    engineText(r.a, "alpha question")
    voice.onCapsuleText?("alpha question", r.a)
    #expect(poster.questions.isEmpty, "text of A never reaches chat B")
    #expect(pet.store.conversation.phase == .recording, "B keeps recording")
    engineText(r.b, "bravo question")
    expectOnlyB(r.chatB)
  }

  @Test(arguments: [false, true])
  func textOfBFirstThenLateA(stopABeforeNewChat: Bool) throws {
    let r = try recordAThenB(stopABeforeNewChat: stopABeforeNewChat)
    engineText(r.b, "bravo question")
    engineText(r.a, "alpha question")
    voice.onCapsuleText?("alpha question", r.a)
    expectOnlyB(r.chatB)
  }

  @Test func textWithoutRecordingIdIsDropped() throws {
    clickOwl()
    let b = try #require(voice.capsuleRid)
    voice.onCapsuleText?("alpha question", nil)
    #expect(poster.questions.isEmpty)
    engineText(b, "bravo question")
    expectOnlyB(pet.store.conversation.conversationId)
  }
}
