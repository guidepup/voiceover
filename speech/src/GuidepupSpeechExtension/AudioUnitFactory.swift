import AVFoundation
import CoreAudioKit
import Foundation

public final class AudioUnitFactory: NSObject, AUAudioUnitFactory {
    public var auAudioUnit: AUAudioUnit?

    public func beginRequest(with context: NSExtensionContext) {}

    @objc public func createAudioUnit(
        with componentDescription: AudioComponentDescription
    ) throws -> AUAudioUnit {
        let audioUnit = try GuidepupSpeechExtensionAudioUnit(
            componentDescription: componentDescription,
            options: []
        )

        auAudioUnit = audioUnit

        return audioUnit
    }
}