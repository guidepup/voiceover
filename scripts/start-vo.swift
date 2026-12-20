import Darwin

// Use the private start entry point invoked by the VoiceOver keyboard shortcut.
let libraryPath = "/usr/lib/libScreenReader.dylib"

guard let library = dlopen(libraryPath, RTLD_NOW) else {
  let message = dlerror().map { String(cString: $0) } ?? "unknown error"
  fputs("Unable to load \(libraryPath): \(message)\n", stderr)
  exit(EXIT_FAILURE)
}

guard let symbol = dlsym(library, "_ScreenReaderStart") else {
  let message = dlerror().map { String(cString: $0) } ?? "unknown error"
  fputs("Unable to find _ScreenReaderStart: \(message)\n", stderr)
  exit(EXIT_FAILURE)
}

typealias StartScreenReader = @convention(c) (Int32) -> Void
unsafeBitCast(symbol, to: StartScreenReader.self)(0)
