// CallRecorder: records both sides of a call (system audio + your microphone) into one .m4a.
//
// Usage: call-recorder <output.m4a> [--mic-only] [--page <Recordings.md> --label <label>]
// System audio comes from a Core Audio process tap (macOS 14.4+), which needs only the
// "System Audio Recording Only" permission (no screen recording). The mic is recorded alongside.
// Both go to temporary files and are mixed into <output.m4a> on SIGINT/SIGTERM.
// Only use with the other person's consent.

import AVFoundation
import CoreAudio
import Foundation

/// Print a message to stderr and exit with the given code.
func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

/// Read a fixed-size Core Audio property from an object.
func getProperty<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

/// Return the UID of the current default output device (the tap's aggregate device is clocked by it).
func defaultOutputUID() -> String {
    guard let device = getProperty(AudioObjectID(kAudioObjectSystemObject),
                                   kAudioHardwarePropertyDefaultSystemOutputDevice, AudioObjectID(0)),
          let uid = getProperty(device, kAudioDevicePropertyDeviceUID, "" as CFString) else {
        fail("Could not find the default output device.")
    }
    return uid as String
}

/// Captures everything the Mac plays (all processes) through a private process tap and writes it to a file.
final class SystemAudioTap {
    let url: URL
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private(set) var framesWritten: AVAudioFramePosition = 0

    init(url: URL) { self.url = url }

    /// Create the tap and a private aggregate device around it, then start writing its audio to `url`.
    func start() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        description.name = "interview-rec tap"
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else {
            throw err("Could not create the system-audio tap (needs macOS 14.4+).")
        }
        guard var format = getProperty(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
              let avFormat = AVAudioFormat(streamDescription: &format) else {
            throw err("Could not read the tap's audio format.")
        }

        let outputUID = defaultOutputUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "interview-rec",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr else {
            throw err("Could not create the private aggregate device.")
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: avFormat.sampleRate,
            AVNumberOfChannelsKey: avFormat.channelCount,
            AVEncoderBitRateKey: 64_000 * Int(avFormat.channelCount),
        ]
        file = try AVAudioFile(forWriting: url, settings: settings,
                               commonFormat: .pcmFormatFloat32, interleaved: avFormat.isInterleaved)

        let queue = DispatchQueue(label: "interview-rec.tap")
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            guard let self, let file = self.file,
                  let buffer = AVAudioPCMBuffer(pcmFormat: avFormat, bufferListNoCopy: input, deallocator: nil),
                  buffer.frameLength > 0 else { return }
            try? file.write(from: buffer)
            self.framesWritten += AVAudioFramePosition(buffer.frameLength)
        }
        guard status == noErr, AudioDeviceStart(aggregateID, procID) == noErr else {
            throw err("Could not start reading system audio.")
        }
    }

    /// Stop the IO proc and tear down the aggregate device and tap; returns true if audio was written.
    func stop() -> Bool {
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        file = nil   // closes and finalises the file
        return framesWritten > 0
    }

    private func err(_ message: String) -> NSError {
        NSError(domain: "call-recorder", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Ask for microphone access (blocks on the first-time prompt) and return whether it was granted.
func requestMicAccess() -> Bool {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: return true
    case .notDetermined:
        let done = DispatchSemaphore(value: 0)
        var granted = false
        AVCaptureDevice.requestAccess(for: .audio) { ok in granted = ok; done.signal() }
        done.wait()
        return granted
    default: return false
    }
}

/// Start recording the default microphone to `url` (mono AAC).
func startMic(to url: URL) -> AVAudioRecorder? {
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                                   AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000]
    guard let recorder = try? AVAudioRecorder(url: url, settings: settings), recorder.record() else { return nil }
    return recorder
}

/// Mix the given audio files (all starting at time zero) into one AAC .m4a at `out`.
func mix(_ inputs: [URL], into out: URL) async throws {
    let composition = AVMutableComposition()
    for url in inputs {
        let asset = AVURLAsset(url: url)
        guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
        let duration = try await asset.load(.duration)
        let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        try track?.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: .zero)
    }
    guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
        throw NSError(domain: "call-recorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot create exporter"])
    }
    try? FileManager.default.removeItem(at: out)
    try await export.export(to: out, as: .m4a)
}

/// Return the value after `flag` in the arguments, if present.
func argValue(_ flag: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: flag), i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}

let args = CommandLine.arguments
guard args.count >= 2 else { fail("Usage: call-recorder <output.m4a> [--mic-only] [--page <Recordings.md> --label <label>]", code: 2) }
let micOnly = args.contains("--mic-only")
let pageURL = argValue("--page").map { URL(fileURLWithPath: $0) }
let label = argValue("--label") ?? "Interview"
let outURL = URL(fileURLWithPath: CommandLine.arguments[1])
let base = outURL.deletingPathExtension().path
let themURL = URL(fileURLWithPath: base + ".them.tmp.m4a")
let meURL = URL(fileURLWithPath: base + ".me.tmp.m4a")
let startedAt = Date()

let tap = SystemAudioTap(url: themURL)
if !micOnly {
    do { try tap.start() } catch { fail("\(error.localizedDescription)\nAllow it in System Settings → Privacy & Security → System Audio Recording Only.") }
}
let mic = requestMicAccess() ? startMic(to: meURL) : nil
if mic == nil { FileHandle.standardError.write("Mic unavailable: recording the other side only.\n".data(using: .utf8)!) }
print(micOnly ? "Recording your mic to \(outURL.path). Send SIGINT to stop." : "Recording both sides to \(outURL.path). Send SIGINT to stop.")

/// Insert a playable entry for the recording at the top of the Recordings page (newest first).
func addToPage(_ page: URL, file: URL, duration: String) {
    let marker = "<!-- recordings: newest first, added by interview-rec -->"
    let name = file.lastPathComponent
    let parts = name.split(separator: " ", maxSplits: 2)
    let time = parts.count > 1 ? String(parts[1]) : ""
    let stamp = parts.count > 1 && time.count == 4 ? "\(parts[0]) \(time.prefix(2)):\(time.suffix(2))" : name
    let entry = "\n\n## \(stamp) · \(label) (\(duration))\n![[\(name)]]"
    var text = (try? String(contentsOf: page, encoding: .utf8)) ?? "# Interview recordings\n\n\(marker)\n"
    if !text.contains(marker) { text += "\n\(marker)\n" }
    if let range = text.range(of: marker) { text.replaceSubrange(range, with: marker + entry) }
    do { try text.write(to: page, atomically: true, encoding: .utf8); print("Added to Recordings.md") }
    catch { FileHandle.standardError.write("Could not update the Recordings page: \(error.localizedDescription)\n".data(using: .utf8)!) }
}

/// Stop both sources, mix what was captured, delete the temporary tracks and exit.
func finishAndExit() async -> Never {
    let wroteThem = tap.stop()
    let micSeconds = mic?.currentTime ?? 0
    mic?.stop()
    var parts: [URL] = []
    if wroteThem { parts.append(themURL) }
    if micSeconds > 0 { parts.append(meURL) }
    guard !parts.isEmpty else { fail("Nothing was recorded (check System Audio Recording and Microphone permissions).") }
    do { try await mix(parts, into: outURL) } catch { fail("Mixing failed: \(error.localizedDescription). Raw tracks kept next to the output.") }
    if ProcessInfo.processInfo.environment["KEEP_TRACKS"] == nil {   // KEEP_TRACKS=1 keeps both sides for debugging
        [themURL, meURL].forEach { try? FileManager.default.removeItem(at: $0) }
    }
    let seconds = Int(Date().timeIntervalSince(startedAt))
    let sides = [wroteThem ? "them" : nil, micSeconds > 0 ? "you" : nil].compactMap { $0 }.joined(separator: " + ")
    let duration = "\(seconds / 60)m \(seconds % 60)s"
    print("Saved \(outURL.path) (\(duration))")
    FileHandle.standardError.write("Sides captured: \(sides)\n".data(using: .utf8)!)
    if let pageURL { addToPage(pageURL, file: outURL, duration: micOnly ? duration : duration + ", both sides") }
    exit(0)
}

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler { Task { await finishAndExit() } }
    source.resume()
    signalSources.append(source)
}
dispatchMain()
