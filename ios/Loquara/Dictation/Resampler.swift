import AVFoundation

/// Turns whatever the microphone delivers into 16 kHz mono. Used only on the audio thread; it follows
/// format changes, e.g. when headphones are connected.
final class Resampler {
    private static let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Double(SampleBuffer.sampleRate),
        channels: 1,
        interleaved: false
    )!

    private var converter: AVAudioConverter?

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.format.sampleRate > 0 else { return nil }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: Self.target)
        }
        let ratio = Self.target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else {
            return nil
        }
        var error: NSError?
        var isProvided = false
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if isProvided {
                inputStatus.pointee = .noDataNow
                return nil
            }
            isProvided = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error ? nil : output
    }
}
