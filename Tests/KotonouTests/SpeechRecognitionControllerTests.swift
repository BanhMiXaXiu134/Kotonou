import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("SpeechRecognitionController Tests")
@MainActor
struct SpeechRecognitionControllerTests {
    @Test("VoiceMeteringStore clamps level into [0, 1] and resets cleanly")
    func meteringStoreClamping() {
        let store = VoiceMeteringStore()
        #expect(store.audioLevel == 0)

        store.update(level: 0.65)
        #expect(store.audioLevel == 0.65)

        store.update(level: 2.5)
        #expect(store.audioLevel == 1.0)

        store.update(level: -0.4)
        #expect(store.audioLevel == 0.0)

        store.update(level: 0.4)
        store.reset()
        #expect(store.audioLevel == 0.0)
    }

    @Test("Generation ID advances monotonically across locale switches and stopListening")
    func monotonicGenerationAndLocaleSwitch() {
        let controller = SpeechRecognitionController()
        let g0 = controller.generationID
        #expect(controller.shouldAcceptTranscript(for: g0) == true)
        #expect(controller.selectedLocale == .japanese)

        controller.switchLocale(.vietnamese) { _ in }
        let g1 = controller.generationID
        #expect(g1 > g0)
        #expect(controller.selectedLocale == .vietnamese)
        #expect(controller.shouldAcceptTranscript(for: g0) == false)
        #expect(controller.shouldAcceptTranscript(for: g1) == true)
        #expect(controller.transcript == "")

        // Switching to the already-active locale is a safe no-op
        controller.switchLocale(.vietnamese) { _ in }
        #expect(controller.generationID == g1)

        controller.stopListening()
        let g2 = controller.generationID
        #expect(g2 > g1)
        #expect(controller.shouldAcceptTranscript(for: g1) == false)
        #expect(controller.isListening == false)
        #expect(controller.meteringStore.audioLevel == 0)
    }
}
