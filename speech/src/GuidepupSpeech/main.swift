import AVFoundation
import Darwin
import Foundation
import SwiftUI

let args = Set(CommandLine.arguments.dropFirst())

if args.contains("--register") {
    AVSpeechSynthesisProviderVoice.updateSpeechVoices()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))

    let line = "{\"type\":\"registered\"}\n"

    _ = line.withCString { Darwin.write(STDOUT_FILENO, $0, strlen($0)) }

    exit(EXIT_SUCCESS)
} else if args.contains("--listen") {
    Darwin.signal(SIGPIPE, SIG_IGN)

    do {
        let server = try SpeechSocketServer()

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
