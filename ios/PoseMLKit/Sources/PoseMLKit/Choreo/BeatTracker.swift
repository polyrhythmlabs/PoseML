// Music beats from the video's soundtrack: spectral-flux onsets, tempo from autocorrelation
// with a dance-tempo prior, then Ellis-style dynamic programming for the beat times.

import AVFoundation
import Accelerate
import Foundation

public struct BeatGrid: Codable, Sendable {
    public var bpm: Double
    public var beats: [Double]
    /// False when there was no usable audio and the grid is just a metronome.
    public var fromMusic: Bool

    public static func metronome(duration: Double, bpm: Double = 110) -> BeatGrid {
        BeatGrid(bpm: bpm, beats: Array(stride(from: 0, to: duration, by: 60 / bpm)), fromMusic: false)
    }
}

public enum BeatTracker {
    static let sampleRate = 22050.0, hop = 256, window = 1024
    static let frameRate = sampleRate / Double(hop)

    public static func analyze(url: URL) async throws -> BeatGrid {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
            let audio = try? decode(asset: asset, track: track), let grid = beats(in: audio)
        else { return .metronome(duration: duration) }
        return grid
    }

    /// Onset strength over time, for lining two recordings of a song up. Empty without audio.
    public static func envelope(url: URL) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
            let audio = try? decode(asset: asset, track: track) else { return [] }
        return onsetEnvelope(audio)
    }

    static func decode(asset: AVAsset, track: AVAssetTrack) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(out)
        guard reader.startReading() else { throw ChoreoError.unreadable("audio") }
        var samples: [Float] = []
        while let buffer = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let n = CMBlockBufferGetDataLength(block) / 4
            // Honour leading gaps so beat times stay on the media timeline.
            let start = Int(CMSampleBufferGetPresentationTimeStamp(buffer).seconds * sampleRate)
            if start > samples.count + 1024 {
                samples += [Float](repeating: 0, count: start - samples.count)
            }
            var chunk = [Float](repeating: 0, count: n)
            _ = chunk.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress!)
            }
            samples += chunk
        }
        return samples
    }

    static func onsetEnvelope(_ x: [Float]) -> [Float] {
        let bins = window / 2
        guard x.count > window * 4,
            let fft = vDSP.FFT(log2n: vDSP_Length(log2(Double(window))), radix: .radix2, ofType: DSPSplitComplex.self)
        else { return [] }
        let win = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: window, isHalfWindow: false)
        // Pool FFT bins into ~log-spaced bands so bass and hats count equally.
        var edges: [Int] = [1]
        while edges.last! < bins { edges.append(max(edges.last! + 1, Int(Double(edges.last!) * 1.18))) }
        edges[edges.count - 1] = bins
        let bands = edges.count - 1
        let frames = (x.count - window) / hop
        var prev = [Float](repeating: 0, count: bands), env = [Float](repeating: 0, count: frames)
        var re = [Float](repeating: 0, count: bins), im = re, mag = re
        for f in 0..<frames {
            let seg = vDSP.multiply(x[(f * hop)..<(f * hop + window)], win)
            re.withUnsafeMutableBufferPointer { r in
                im.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    seg.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(bins))
                    }
                    fft.forward(input: split, output: &split)
                    vDSP_zvabs(&split, 1, &mag, 1, vDSP_Length(bins))
                }
            }
            var flux: Float = 0
            for b in 0..<bands {
                var s: Float = 0
                for k in edges[b]..<edges[b + 1] { s += mag[k] }
                let v = log1p(10 * s / Float(edges[b + 1] - edges[b]))
                flux += max(v - prev[b], 0); prev[b] = v
            }
            env[f] = f == 0 ? 0 : flux
        }
        // Remove the slow trend, then normalise.
        let r = Int(frameRate * 0.4)
        var cum = [Float](repeating: 0, count: frames + 1)
        for i in 0..<frames { cum[i + 1] = cum[i] + env[i] }
        var out = env
        for i in 0..<frames {
            let a = max(0, i - r), b = min(frames, i + r + 1)
            out[i] = max(0, env[i] - (cum[b] - cum[a]) / Float(b - a))
        }
        let sd = (vDSP.meanSquare(out)).squareRoot()
        return sd > 1e-6 ? vDSP.divide(out, sd) : []
    }

    static func beats(in audio: [Float]) -> BeatGrid? {
        let env = onsetEnvelope(audio)
        guard env.count > Int(frameRate * 4) else { return nil }
        // Tempo: autocorrelation x log-normal prior around 115 BPM.
        func ac(_ lag: Int) -> Float {
            let n = env.count - lag
            guard n > 0 else { return 0 }
            var s: Float = 0
            env.withUnsafeBufferPointer {
                vDSP_dotpr($0.baseAddress!, 1, $0.baseAddress! + lag, 1, &s, vDSP_Length(n))
            }
            return s / Float(n)
        }
        let lo = Int(frameRate * 60 / 190), hi = Int(frameRate * 60 / 60)
        var best = (lag: 0.0, score: -Float.infinity)
        for lag in lo...hi {
            let bpm = 60 * frameRate / Double(lag)
            let prior = Float(exp(-0.5 * pow(log2(bpm / 115) / 0.6, 2)))
            let s = (ac(lag) + 0.5 * ac(2 * lag) + 0.25 * ac(4 * lag)) * prior
            if s > best.score { best = (Double(lag), s) }
        }
        guard best.score > 0 else { return nil }
        // Sharpen the period using a long lag (8 beats), which divides quantisation by 8.
        let coarse = best.lag
        var fine = (period: coarse, score: -Float.infinity)
        let c8 = Int(coarse * 8)
        for lag in (c8 - 6)...(c8 + 6) where lag > 0 && lag < env.count / 2 {
            let s = ac(lag); if s > fine.score { fine = (Double(lag) / 8, s) }
        }
        let period = fine.period

        // DP: each beat wants onset strength and a predecessor one period earlier.
        var score = env, back = [Int](repeating: -1, count: env.count)
        let tight: Float = 300
        for i in env.indices {
            let a = i - Int(period * 1.6), b = i - Int(period * 0.6)
            guard b >= 0 else { continue }
            var m = -Float.infinity, mi = -1
            for j in max(a, 0)...b {
                let r = log(Float(Double(i - j) / period))
                let s = score[j] - tight * r * r / 3
                if s > m { m = s; mi = j }
            }
            if mi >= 0, m > 0 { score[i] = env[i] + m; back[i] = mi }
        }
        var i = (max(0, env.count - Int(period * 1.5))..<env.count).max { score[$0] < score[$1] }!
        var frames: [Int] = [i]
        while back[i] >= 0 { i = back[i]; frames.append(i) }
        let half = Double(window) / 2 / sampleRate
        let beats = frames.reversed().map { Double($0) / frameRate + half }
        guard beats.count > 4 else { return nil }
        return BeatGrid(bpm: 60 * frameRate / period, beats: beats, fromMusic: true)
    }
}
