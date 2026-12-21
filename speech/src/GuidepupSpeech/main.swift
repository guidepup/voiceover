import AVFoundation
import Darwin
import Foundation
import SwiftUI

let args = Set(CommandLine.arguments.dropFirst())
var activeServer: SpeechSocketServer?

if args.contains("--register") {
    AVSpeechSynthesisProviderVoice.updateSpeechVoices()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))

    let line = "{\"type\":\"registered\"}\n"

    _ = line.withCString { Darwin.write(STDOUT_FILENO, $0, strlen($0)) }

    exit(EXIT_SUCCESS)
} else if args.contains("--listen") {
    do {
        let server = try SpeechSocketServer()

        activeServer = server

        try server.start()

        dispatchMain()
    } catch {
        let message = "GuidepupSpeech error: \(error)\n"

        _ = message.withCString { Darwin.write(STDERR_FILENO, $0, strlen($0)) }

        exit(EXIT_FAILURE)
    }
} else {
    GuidepupSpeech.main()
}
