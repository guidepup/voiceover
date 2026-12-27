import AVFoundation
import Darwin
import Foundation

public final class GuidepupSpeechExtensionAudioUnit:
    AVSpeechSynthesisProviderAudioUnit
{
    private static let voiceIdentifier = "GuidepupSpeechExtension"
    private static let ipcQueue = DispatchQueue(
        label: "dev.guidepup.speech.ipc",
        qos: .userInteractive
    )

    private var outputBusArray: AUAudioUnitBusArray!

    @objc public override init(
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
            let buffers = UnsafeMutableAudioBufferListPointer(
                outputAudioBufferList
            )
            let byteCount = Int(frameCount) * MemoryLayout<Float>.size

            guard !buffers.isEmpty else {
                return kAudio_ParamError
            }

            for index in 0..<buffers.count {
                guard
                    let rawData = buffers[index].mData,
                    Int(buffers[index].mDataByteSize) >= byteCount
                else {
                    return kAudio_ParamError
                }

                memset(rawData, 0, byteCount)
                buffers[index].mDataByteSize = UInt32(byteCount)
            }

            let flags: AudioUnitRenderActionFlags = [
                .offlineUnitRenderAction_Complete,
                .unitRenderAction_OutputIsSilence,
            ]

            actionFlags.pointee |= flags.rawValue

            return noErr
        }
    }

    public override func synthesizeSpeechRequest(
        _ speechRequest: AVSpeechSynthesisProviderRequest
    ) {
        guard
            let speech = Self.extractSpeech(
                from: speechRequest.ssmlRepresentation
            )
        else {
            return
        }

        Self.ipcQueue.async {
            do {
                try Self.sendSpeech(speech)
            } catch let error as NSError
                where error.domain == NSPOSIXErrorDomain
                && (error.code == Int(ENOENT)
                    || error.code == Int(ECONNREFUSED))
            {
                // No speech server is currently listening.
            } catch {
                NSLog("GuidepupSpeech: %@", String(reflecting: error))
            }
        }
    }

    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            [
                AVSpeechSynthesisProviderVoice(
                    name: "GuidepupSpeechExtensionVoice",
                    identifier: Self.voiceIdentifier,
                    primaryLanguages: ["en-US"],
                    supportedLanguages: ["en-US"]
                )
            ]
        }
        set {}
    }

    private static func extractSpeech(from ssml: String) -> String? {
        if let text = trimmedNonEmpty(
            AVSpeechUtterance(
                ssmlRepresentation: normalizeForSpeechString(ssml)
            )?.speechString
        ) {
            return text
        }

        if let text = trimmedNonEmpty(
            (try? XMLDocument(data: Data(ssml.utf8), options: []))?.stringValue
        ) {
            return text
        }

        return trimmedNonEmpty(
            ssml.replacingOccurrences(
                of: "<[^>]+>",
                with: "",
                options: .regularExpression
            )
        )
    }

    // speechString turns breaks into spaces, so "Control<break/>-Option" would
    // become "Control -Option", and it drops the text inside <phoneme>. Breaks
    // next to another tag stay, as they separate phrases and spelled out letters.
    private static func normalizeForSpeechString(_ ssml: String) -> String {
        ssml.replacingOccurrences(
            of: "</?phoneme[^>]*>|(?<=[^>])<break[^>]*>(?=[^<])",
            with: "",
            options: .regularExpression
        )
    }

    private static func trimmedNonEmpty(_ string: String?) -> String? {
        guard
            let trimmed = string?.trimmingCharacters(
                in: .whitespacesAndNewlines
            ),
            !trimmed.isEmpty
        else {
            return nil
        }

        return trimmed
    }

    private static func sendSpeech(_ speech: String) throws {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)

        guard descriptor >= 0 else {
            throw posixError()
        }

        defer { close(descriptor) }

        var noSigPipe: Int32 = 1

        guard
            setsockopt(
                descriptor,
                SOL_SOCKET,
                SO_NOSIGPIPE,
                &noSigPipe,
                socklen_t(MemoryLayout.size(ofValue: noSigPipe))
            ) == 0
        else {
            throw posixError()
        }

        var sendTimeout = timeval(tv_sec: 1, tv_usec: 0)

        guard
            setsockopt(
                descriptor,
                SOL_SOCKET,
                SO_SNDTIMEO,
                &sendTimeout,
                socklen_t(MemoryLayout.size(ofValue: sendTimeout))
            ) == 0
        else {
            throw posixError()
        }

        guard
            let groupID = Bundle.main.object(
                forInfoDictionaryKey: "GuidepupAppGroup"
            ) as? String,
            !groupID.isEmpty,
            let groupURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: groupID
            )
        else {
            throw posixError(ENOENT)
        }

        let path = groupURL.appendingPathComponent("s.sock").path
        let pathBytes = path.utf8CString

        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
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

        while true {
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, addressLength)
                }
            }

            if result == 0 { break }
            if errno == EINTR { continue }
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
                    throw posixError(written == 0 ? EPIPE : errno)
                }

                offset += written
            }
        }
    }

    private static func posixError(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
}
