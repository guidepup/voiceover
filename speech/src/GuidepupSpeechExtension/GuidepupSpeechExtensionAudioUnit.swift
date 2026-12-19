import AVFoundation
import CoreAudioKit
import Darwin
import Foundation

public final class GuidepupSpeechExtensionAudioUnit: AVSpeechSynthesisProviderAudioUnit {
    private static let voiceIdentifier = "GuidepupSpeechExtension"

    private var outputBusArray: AUAudioUnitBusArray!

    @objc override init(
        componentDescription: AudioComponentDescription,
        options: AudioComponentInstantiationOptions
    ) throws {
        let format = AVAudioFormat(
            standardFormatWithSampleRate: 22_050,
            channels: 1
        )!
        let outputBus = try AUAudioUnitBus(format: format)

        try super.init(
            componentDescription: componentDescription,
            options: options
        )

        outputBusArray = AUAudioUnitBusArray(
            audioUnit: self,
            busType: .output,
            busses: [outputBus]
        )
    }

    public override var channelCapabilities: [NSNumber]? {
        [0, 1]
    }

    public override var outputBusses: AUAudioUnitBusArray {
        outputBusArray
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        { actionFlags, _, frameCount, _, outputAudioBufferList, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(outputAudioBufferList)

            guard let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                return kAudio_ParamError
            }

            data.update(repeating: 0, count: Int(frameCount))
            actionFlags.pointee = .offlineUnitRenderAction_Complete

            return noErr
        }
    }

    public override func synthesizeSpeechRequest(
        _ speechRequest: AVSpeechSynthesisProviderRequest
    ) {
        let ssml = speechRequest.ssmlRepresentation

        let speech = AVSpeechUtterance(ssmlRepresentation: ssml)?.speechString
            ?? (try? XMLDocument(data: Data(ssml.utf8), options: []))?.stringValue
            ?? ssml.replacingOccurrences(
                of: "<[^>]+>",
                with: "",
                options: .regularExpression
            )

        guard !speech.isEmpty else {
            return
        }

        do {
            try sendSpeech(speech)
        } catch {
            NSLog("GuidepupSpeech: %@", String(reflecting: error))
        }
    }

    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        [
            AVSpeechSynthesisProviderVoice(
                name: "GuidepupSpeechExtensionVoice",
                identifier: Self.voiceIdentifier,
                primaryLanguages: ["en-US"],
                supportedLanguages: ["en-US"]
            )
        ]
    }

    private func sendSpeech(_ speech: String) throws {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)

        guard descriptor >= 0 else {
            throw posixError()
        }

        defer { close(descriptor) }

        var noSigPipe: Int32 = 1

        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout.size(ofValue: noSigPipe))
        ) == 0 else {
            throw posixError()
        }

        guard
            let groupID = Bundle.main.object(
                forInfoDictionaryKey: "GuidepupAppGroup"
            ) as? String,
            let groupURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: groupID
            )
        else {
            throw posixError(ENOENT)
        }

        let path = groupURL.appendingPathComponent("s.sock").path
        let pathBytes = path.utf8CString

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)

        try withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            guard pathBytes.count <= bytes.count else {
                throw posixError(ENAMETOOLONG)
            }

            for (index, byte) in pathBytes.enumerated() {
                bytes[index] = UInt8(bitPattern: byte)
            }
        }

        let addressLength = socklen_t(MemoryLayout.size(ofValue: address))

        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, addressLength)
            }
        }

        guard result == 0 else {
            throw posixError()
        }

        let message = Array("speech:\(speech)".utf8)

        try message.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else {
                return
            }

            var offset = 0

            while offset < buffer.count {
                let written = write(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    buffer.count - offset
                )

                if written < 0 && errno == EINTR {
                    continue
                }

                guard written > 0 else {
                    throw posixError()
                }

                offset += written
            }
        }
    }

    private func posixError(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
}