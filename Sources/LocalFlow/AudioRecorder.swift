import AVFoundation

/// Captures the default microphone and converts it to 16 kHz mono Float32, the format Parakeet expects.
///
/// Each recording gets a fresh AVAudioEngine. A long-lived engine keeps the input format it saw at
/// launch, and after the Mac sleeps or the input device changes (a Bluetooth headset switching into
/// its mic mode, for example) it can silently deliver nothing.
final class AudioRecorder {
    private var engine: AVAudioEngine?
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private var buffersReceived = 0
    private let lock = NSLock()
    private(set) var startedAt = Date()

    func start() throws {
        let t0 = Date()
        lock.withLock {
            samples.removeAll(keepingCapacity: true)
            buffersReceived = 0
        }
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        let device = AVCaptureDevice.default(for: .audio)?.localizedName ?? "unknown"
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "LocalFlow", code: 10, userInfo: [NSLocalizedDescriptionKey:
                "microphone \"\(device)\" reported no usable audio format"])
        }
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)

        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        try engine.start()
        startedAt = Date()
        Log.info("mic: started \"\(device)\" at \(Int(inputFormat.sampleRate)) Hz, \(inputFormat.channelCount) ch, in \(ms(since: t0)) ms")
    }

    /// Stops capture and returns everything recorded since `start()`.
    func stop() -> [Float] {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        let (captured, buffers) = lock.withLock { (samples, buffersReceived) }
        Log.info("mic: stopped, \(buffers) buffers, \(captured.count / 16) ms of audio")
        return captured
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        // If the device's format changed mid-recording, rebuild the converter to match.
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
        }
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.floatChannelData else { return }
        let chunk = UnsafeBufferPointer(start: data[0], count: Int(out.frameLength))
        lock.withLock {
            buffersReceived += 1
            samples.append(contentsOf: chunk)
        }
    }
}
