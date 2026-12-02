// MicRecorder: records the default microphone to an .m4a file until it receives SIGINT or SIGTERM.
//
// Usage: mic-recorder <output.m4a>
// Records only your own microphone (no system audio), for debriefing your own interview answers.
// Started and stopped by the `interview-rec` wrapper script next to this file.

import AVFoundation
import Foundation

/// Print a message to stderr and exit with the given code.
func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

/// Ask for microphone access (blocks until the user answers the first-time prompt) and return whether it was granted.
func requestMicAccess() -> Bool {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized:
        return true
    case .notDetermined:
        let done = DispatchSemaphore(value: 0)
        var granted = false
        AVCaptureDevice.requestAccess(for: .audio) { ok in granted = ok; done.signal() }
        done.wait()
        return granted
    default:
        return false
    }
}

/// Start an AAC recorder (mono, 32 kHz, ~48 kbps: about 20 MB per hour) writing to `url`.
func startRecorder(to url: URL) -> AVAudioRecorder {
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 32_000,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 48_000,
    ]
    guard let recorder = try? AVAudioRecorder(url: url, settings: settings) else {
        fail("Could not create recorder for \(url.path)")
    }
    guard recorder.record() else { fail("Recorder failed to start (is the mic in use or blocked?)") }
    return recorder
}

/// Install SIGINT/SIGTERM handlers that stop the recorder cleanly (so the file is finalised) and exit.
func stopOnSignals(_ recorder: AVAudioRecorder) -> [DispatchSourceSignal] {
    return [SIGINT, SIGTERM].map { sig in
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler {
            let seconds = Int(recorder.currentTime)
            recorder.stop()
            print("Saved \(recorder.url.path) (\(seconds / 60)m \(seconds % 60)s)")
            exit(0)
        }
        source.resume()
        return source
    }
}

guard CommandLine.arguments.count == 2 else { fail("Usage: mic-recorder <output.m4a>", code: 2) }
let outURL = URL(fileURLWithPath: CommandLine.arguments[1])
guard requestMicAccess() else {
    fail("Microphone access denied. Allow it in System Settings → Privacy & Security → Microphone.")
}
let recorder = startRecorder(to: outURL)
let signalSources = stopOnSignals(recorder)
print("Recording to \(outURL.path). Send SIGINT to stop.")
dispatchMain()
