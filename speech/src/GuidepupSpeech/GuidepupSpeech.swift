import AVFoundation
import SwiftUI

struct GuidepupSpeech: App {
    var body: some Scene {
        WindowGroup {
            Text("GuidepupSpeech speech target")
                .onAppear {
                    AVSpeechSynthesisProviderVoice.updateSpeechVoices()
                }
        }
    }
}
