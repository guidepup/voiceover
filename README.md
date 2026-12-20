# Guidepup VoiceOver

This repository builds and publishes two macOS components for [Guidepup](https://github.com/guidepup/guidepup): portable VoiceOver preferences and the Guidepup Speech app.

## Components

### Portable VoiceOver preferences

Versioned preference bundles provide a known, reproducible VoiceOver configuration for automation without modifying a user's existing settings. Each supported macOS release has its own DMG. The bundles are used by `@guidepup/setup` and `@guidepup/guidepup`.

### Guidepup Speech

The Guidepup Speech app contains an Audio Unit speech extension. It provides a speech output channel for VoiceOver automation, allowing Guidepup to receive spoken phrases.

## Releases

Each GitHub Release publishes both components:

| Asset                                         | Contents                                         |
| --------------------------------------------- | ------------------------------------------------ |
| `guidepup-voiceover-preferences-macos-15.dmg` | Portable preferences for macOS 15                |
| `guidepup-voiceover-preferences-macos-26.dmg` | Portable preferences for macOS 26                |
| `guidepup-voiceover-preferences-xcode-27.dmg` | Portable preferences for macOS 27                |
| `guidepup-speech-macos.zip`                   | Guidepup Speech app and its Audio Unit extension |

## License

The original content in this repository, including scripts, workflows, documentation, VoiceOver preference configurations, and Guidepup Speech, is licensed under the [MIT License](./LICENSE).

This repository does not distribute Apple's VoiceOver software.
