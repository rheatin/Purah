// Sources/PurahCore/Services/SystemAudioLiveMonitor.swift
import Foundation
import CoreAudio
import os.lock

/// Display-rate snapshot consumed once per visual frame by `WaveMeterAmbientView`.
/// Uses peak-hold latching on the audio thread so fast 10ms drum/vocal transients
/// are never lost between 30fps display frames.
public struct AudioRhythmSnapshot: Sendable, Equatable {
    public let level: Float
    public let bass: Float
    public let vocal: Float
    public let beat: Float
    public let hasLiveAudio: Bool

    public init(level: Float, bass: Float, vocal: Float, beat: Float, hasLiveAudio: Bool) {
        self.level = level
        self.bass = bass
        self.vocal = vocal
        self.beat = beat
        self.hasLiveAudio = hasLiveAudio
    }

    public static let silent = AudioRhythmSnapshot(level: 0, bass: 0, vocal: 0, beat: 0, hasLiveAudio: false)
}

/// Zero-allocation 2nd-order Biquad filter (Direct Form II Transposed) for real-time audio thread use.
internal struct AudioBiquadFilter: Sendable {
    var b0: Float = 1
    var b1: Float = 0
    var b2: Float = 0
    var a1: Float = 0
    var a2: Float = 0
    private var z1: Float = 0
    private var z2: Float = 0

    static func lowPass(cutoffHz: Double, sampleRate: Double, q: Double = 0.70710678) -> AudioBiquadFilter {
        let sr = max(sampleRate, 8_000.0)
        let fc = min(max(cutoffHz, 20.0), sr * 0.45)
        let w0 = 2.0 * Double.pi * fc / sr
        let cosW0 = cos(w0)
        let alpha = sin(w0) / (2.0 * max(q, 0.1))
        let a0 = 1.0 + alpha
        var f = AudioBiquadFilter()
        f.b0 = Float(((1.0 - cosW0) * 0.5) / a0)
        f.b1 = Float((1.0 - cosW0) / a0)
        f.b2 = f.b0
        f.a1 = Float((-2.0 * cosW0) / a0)
        f.a2 = Float((1.0 - alpha) / a0)
        return f
    }

    static func highPass(cutoffHz: Double, sampleRate: Double, q: Double = 0.70710678) -> AudioBiquadFilter {
        let sr = max(sampleRate, 8_000.0)
        let fc = min(max(cutoffHz, 20.0), sr * 0.45)
        let w0 = 2.0 * Double.pi * fc / sr
        let cosW0 = cos(w0)
        let alpha = sin(w0) / (2.0 * max(q, 0.1))
        let a0 = 1.0 + alpha
        var f = AudioBiquadFilter()
        f.b0 = Float(((1.0 + cosW0) * 0.5) / a0)
        f.b1 = Float(-(1.0 + cosW0) / a0)
        f.b2 = f.b0
        f.a1 = Float((-2.0 * cosW0) / a0)
        f.a2 = Float((1.0 - alpha) / a0)
        return f
    }

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }
}

/// Pure, zero-allocation 3-band rhythm & onset DSP engine (testable off the audio thread).
///
/// Separates incoming mono PCM into:
/// - **Sub-Bass / Kick** (2nd-order Butterworth LP @ 140 Hz)
/// - **Vocals / Lead Mid** (2nd-order Butterworth BP 250–2800 Hz)
/// - **Highs / Percussion** (residual > 2800 Hz)
///
/// Uses per-frame RMS + slow Adaptive Gain Control (AGC) + logarithmic compression so
/// loudness-compressed pop tracks never flatline at 1.0, plus half-wave rectified spectral
/// flux with refractory debounce for crisp beat & vocal-accent detection.
internal struct AudioRhythmDSP: Sendable {
    struct FrameAnalysis: Sendable {
        let level: Float
        let bass: Float
        let vocal: Float
        let beat: Float
        let rms: Float
        let isAudible: Bool
    }

    private(set) var sampleRate: Double
    private var bassLP: AudioBiquadFilter
    private var vocalHP: AudioBiquadFilter
    private var vocalLP: AudioBiquadFilter

    // Slow AGC ceiling tracks local loudness (~1.8s release) so both quiet verses
    // and brickwalled choruses keep full dynamic contrast without clipping to 1.0.
    private var agcCeiling: Float = 0.18
    private var prevBassNorm: Float = 0.0
    private var prevVocalNorm: Float = 0.0
    private var prevHighNorm: Float = 0.0
    private var avgBassFlux: Float = 0.02
    private var avgVocalFlux: Float = 0.02
    private var avgHighFlux: Float = 0.02
    private var bassRefractoryMs: Double = 0.0
    private var vocalRefractoryMs: Double = 0.0

    init(sampleRate: Double = 48_000.0) {
        let sr = max(sampleRate, 8_000.0)
        self.sampleRate = sr
        self.bassLP = AudioBiquadFilter.lowPass(cutoffHz: 140.0, sampleRate: sr)
        self.vocalHP = AudioBiquadFilter.highPass(cutoffHz: 250.0, sampleRate: sr)
        self.vocalLP = AudioBiquadFilter.lowPass(cutoffHz: 2_800.0, sampleRate: sr)
    }

    mutating func configure(sampleRate: Double) {
        let sr = max(sampleRate, 8_000.0)
        guard abs(sr - self.sampleRate) > 1.0 else { return }
        self.sampleRate = sr
        self.bassLP = AudioBiquadFilter.lowPass(cutoffHz: 140.0, sampleRate: sr)
        self.vocalHP = AudioBiquadFilter.highPass(cutoffHz: 250.0, sampleRate: sr)
        self.vocalLP = AudioBiquadFilter.lowPass(cutoffHz: 2_800.0, sampleRate: sr)
    }

    mutating func reset() {
        bassLP.reset()
        vocalHP.reset()
        vocalLP.reset()
        agcCeiling = 0.18
        prevBassNorm = 0.0
        prevVocalNorm = 0.0
        prevHighNorm = 0.0
        avgBassFlux = 0.02
        avgVocalFlux = 0.02
        avgHighFlux = 0.02
        bassRefractoryMs = 0.0
        vocalRefractoryMs = 0.0
    }

    /// Processes a contiguous block of mono Float32 samples (after stereo downmix).
    mutating func processMonoFrames(count: Int, sampleAt: (Int) -> Float) -> FrameAnalysis {
        guard count > 0 else {
            return FrameAnalysis(level: 0, bass: 0, vocal: 0, beat: 0, rms: 0, isAudible: false)
        }

        var fullSq: Float = 0
        var bassSq: Float = 0
        var vocalSq: Float = 0
        var highSq: Float = 0
        var rawPeak: Float = 0

        for i in 0..<count {
            let raw = sampleAt(i)
            let s = raw.isFinite ? raw : 0
            let a = abs(s)
            if a > rawPeak { rawPeak = a }
            fullSq += s * s

            let b = bassLP.process(s)
            let v = vocalLP.process(vocalHP.process(s))
            let h = s - b - v

            bassSq += b * b
            vocalSq += v * v
            highSq += h * h
        }

        let invN = 1.0 / Float(count)
        let fullRMS = sqrt(fullSq * invN)
        let bassRMS = sqrt(bassSq * invN)
        let vocalRMS = sqrt(vocalSq * invN)
        let highRMS = sqrt(highSq * invN)

        let frameMs = (Double(count) / sampleRate) * 1_000.0
        bassRefractoryMs = max(bassRefractoryMs - frameMs, 0.0)
        vocalRefractoryMs = max(vocalRefractoryMs - frameMs, 0.0)

        // Silence noise-floor gate
        let isAudible = rawPeak > 0.0025 || fullRMS > 0.0012
        guard isAudible else {
            // Gently decay tracking baselines during pauses so the next song hits cleanly
            agcCeiling = max(agcCeiling * 0.985, 0.08)
            prevBassNorm *= 0.85
            prevVocalNorm *= 0.85
            prevHighNorm *= 0.85
            return FrameAnalysis(level: 0, bass: 0, vocal: 0, beat: 0, rms: fullRMS, isAudible: false)
        }

        // Adaptive Gain Control: track the upper RMS envelope over ~1.8s
        let targetCeiling = max(fullRMS * 1.55, 0.06)
        if targetCeiling > agcCeiling {
            agcCeiling = agcCeiling * 0.82 + targetCeiling * 0.18
        } else {
            let decay = Float(exp(-frameMs / 1_800.0))
            agcCeiling = max(agcCeiling * decay + targetCeiling * (1.0 - decay), 0.06)
        }
        let invCeiling = 1.0 / max(agcCeiling, 0.06)

        // Logarithmic perceptual loudness scaling (prevents loudness-war brickwall saturation)
        let logNorm = Float(1.0 / log(1.0 + 3.8))
        let levelNorm = min(log(1.0 + (fullRMS * invCeiling) * 3.8) * logNorm, 1.0)
        let bassNorm = min(log(1.0 + (bassRMS * 1.40 * invCeiling) * 3.8) * logNorm, 1.0)
        let vocalNorm = min(log(1.0 + (vocalRMS * 1.75 * invCeiling) * 3.8) * logNorm, 1.0)
        let highNorm = min(log(1.0 + (highRMS * 2.10 * invCeiling) * 3.8) * logNorm, 1.0)

        // Half-wave rectified spectral flux (positive energy increases only)
        let bassFlux = max(bassNorm - prevBassNorm, 0.0)
        let vocalFlux = max(vocalNorm - prevVocalNorm, 0.0)
        let highFlux = max(highNorm - prevHighNorm, 0.0)

        prevBassNorm = bassNorm
        prevVocalNorm = vocalNorm
        prevHighNorm = highNorm

        // Adaptive flux baselines (~140ms window)
        let fluxAlpha = Float(1.0 - exp(-frameMs / 140.0))
        avgBassFlux = avgBassFlux * (1.0 - fluxAlpha) + bassFlux * fluxAlpha
        avgVocalFlux = avgVocalFlux * (1.0 - fluxAlpha) + vocalFlux * fluxAlpha
        avgHighFlux = avgHighFlux * (1.0 - fluxAlpha) + highFlux * fluxAlpha

        var bassOnset: Float = 0.0
        let bassThreshold = avgBassFlux * 1.45 + 0.022
        if bassFlux > bassThreshold && bassRefractoryMs <= 0.0 {
            bassOnset = min((bassFlux - bassThreshold) * 6.5 + 0.30, 1.0)
            bassRefractoryMs = 85.0
        }

        var vocalOnset: Float = 0.0
        let vocalThreshold = avgVocalFlux * 1.45 + 0.024
        let highThreshold = avgHighFlux * 1.50 + 0.028
        if (vocalFlux > vocalThreshold || highFlux > highThreshold) && vocalRefractoryMs <= 0.0 {
            let vScore = vocalFlux > vocalThreshold ? (vocalFlux - vocalThreshold) * 5.8 + 0.22 : 0.0
            let hScore = highFlux > highThreshold ? (highFlux - highThreshold) * 5.2 + 0.18 : 0.0
            vocalOnset = min(max(vScore, hScore), 1.0)
            vocalRefractoryMs = 65.0
        }

        let beat = min(max(bassOnset, vocalOnset * 0.85), 1.0)
        return FrameAnalysis(
            level: levelNorm,
            bass: bassNorm,
            vocal: vocalNorm,
            beat: beat,
            rms: fullRMS,
            isAudible: true
        )
    }
}

/// Native real-time macOS system audio tap monitor.
/// Captures live PCM Float32 audio across all audio players (Apple Music, NetEase, QQ Music,
/// Spotify, Chrome, Safari, Podcasts, VLC, IINA) with 3-band Biquad + AGC + Spectral Flux
/// onset detection, automatic CoreAudio output-device latency compensation (Speakers / AirPods),
/// and display-frame peak latching so 30fps visuals never miss fast beats.
public final class SystemAudioLiveMonitor: @unchecked Sendable {
    public static let shared = SystemAudioLiveMonitor()

    public static let maxLatencyOffsetMs: Double = 31 * 10.6
    private static let ringCapacity: Int = 64

    private var tapID: AudioObjectID = 0
    private var aggDeviceID: AudioObjectID = 0
    private var procID: AudioDeviceIOProcID?
    private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    public private(set) var isRunning: Bool = false
    private let lock = os_unfair_lock_t.allocate(capacity: 1)
    /// Serializes `start()` / `stop()`. Callers live on the main thread, the
    /// music heartbeat timer and the app delegate, so two lifecycle calls could
    /// interleave and leave an aggregate device or process tap orphaned (each
    /// leaks a CoreAudio object until logout).
    private let lifecycleLock = os_unfair_lock_t.allocate(capacity: 1)

    private var _peak: Float = 0.0
    private var _bass: Float = 0.0
    private var _vocal: Float = 0.0
    private var _beatPulse: Float = 0.0
    private var _rms: Float = 0.0
    private var _hasLiveAudio: Bool = false

    // Peak-hold latch between audio IOProc callbacks (~94Hz) and display frames (30Hz)
    private var _latchedPeak: Float = 0.0
    private var _latchedBass: Float = 0.0
    private var _latchedVocal: Float = 0.0
    private var _latchedBeat: Float = 0.0
    private var _silentFrames: Int = 0

    // Real-time 3-band DSP state (guarded by `lock` at callback boundaries, lock-free per-sample)
    private var dsp = AudioRhythmDSP(sampleRate: 48_000.0)
    private var activeSampleRate: Double = 48_000.0

    // Latency compensation delay ring buffer (64 slots ≈ 680ms at 512 frames / 48kHz)
    private var levelRing: [Float] = Array(repeating: 0.0, count: ringCapacity)
    private var bassRing: [Float] = Array(repeating: 0.0, count: ringCapacity)
    private var vocalRing: [Float] = Array(repeating: 0.0, count: ringCapacity)
    private var beatRing: [Float] = Array(repeating: 0.0, count: ringCapacity)
    private var audibleRing: [Bool] = Array(repeating: false, count: ringCapacity)
    private var ringIndex: Int = 0

    // Automatic hardware output latency (speakers ~15-30ms, Bluetooth/AirPods ~140-240ms)
    private var _autoHardwareLatencyMs: Double = 0.0
    public var autoHardwareLatencyMs: Double {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return _autoHardwareLatencyMs
    }

    private var _latencyOffsetMs: Double = 0.0
    public var latencyOffsetMs: Double {
        get {
            os_unfair_lock_lock(lock)
            defer { os_unfair_lock_unlock(lock) }
            return _latencyOffsetMs
        }
        set {
            os_unfair_lock_lock(lock)
            _latencyOffsetMs = newValue.isFinite ? min(max(newValue, 0.0), Self.maxLatencyOffsetMs) : 0.0
            os_unfair_lock_unlock(lock)
        }
    }

    /// Real-time perceptual loudness level (0.0 .. 1.0)
    public var currentLevel: Float {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return _peak
    }

    /// Real-time isolated sub-bass / kick drum energy (0.0 .. 1.0)
    public var currentBass: Float {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return _bass
    }

    /// Real-time isolated vocal / mid-range energy (0.0 .. 1.0)
    public var currentVocal: Float {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return _vocal
    }

    /// Instantaneous kick/vocal onset transient trigger (0.0 .. 1.0)
    public var currentBeat: Float {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return _beatPulse
    }

    /// True while real non-silent system audio is actively flowing through the process tap.
    public var isReceivingLiveAudio: Bool {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return _hasLiveAudio
    }

    /// Atomically reads the peak-latched audio snapshot since the last visual frame and
    /// clears the inter-frame latch. Guarantees 30fps visuals never miss ~10ms drum hits.
    public func consumeDisplaySnapshot() -> AudioRhythmSnapshot {
        os_unfair_lock_lock(lock)
        let level = max(_latchedPeak, _peak)
        let bass = max(_latchedBass, _bass)
        let vocal = max(_latchedVocal, _vocal)
        let beat = max(_latchedBeat, _beatPulse)
        let live = _hasLiveAudio
        _latchedPeak = 0.0
        _latchedBass = 0.0
        _latchedVocal = 0.0
        _latchedBeat = 0.0
        os_unfair_lock_unlock(lock)
        return AudioRhythmSnapshot(level: level, bass: bass, vocal: vocal, beat: beat, hasLiveAudio: live)
    }

    private init() {
        lock.initialize(to: os_unfair_lock())
        lifecycleLock.initialize(to: os_unfair_lock())
    }

    deinit {
        stop()
        lock.deallocate()
        lifecycleLock.deallocate()
    }

    public static var isTestingEnvironment: Bool {
        NSClassFromString("XCTest") != nil ||
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
        ProcessInfo.processInfo.arguments.contains(where: { $0.contains("swiftpm-testing-helper") || $0.contains("xctest") })
    }

    public func start() {
        os_unfair_lock_lock(lifecycleLock)
        defer { os_unfair_lock_unlock(lifecycleLock) }
        startLocked()
    }

    public func stop() {
        os_unfair_lock_lock(lifecycleLock)
        defer { os_unfair_lock_unlock(lifecycleLock) }
        stopLocked()
    }

    private func startLocked() {
        guard !isRunning else { return }
        guard !Self.isTestingEnvironment else { return }
        guard #available(macOS 14.2, *) else { return }

        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        var createdTapID: AudioObjectID = 0
        let tapStatus = AudioHardwareCreateProcessTap(desc, &createdTapID)
        guard tapStatus == 0 && createdTapID != 0 else { return }
        self.tapID = createdTapID

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var tapUID: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let uidStatus = withUnsafeMutablePointer(to: &tapUID) { ptr in
            AudioObjectGetPropertyData(createdTapID, &address, 0, nil, &size, ptr)
        }
        guard uidStatus == 0 else {
            AudioHardwareDestroyProcessTap(createdTapID)
            self.tapID = 0
            return
        }

        // Configure zero-latency sub-tap inside private aggregate device
        let subTapDict: [String: Any] = [
            kAudioSubTapUIDKey: tapUID as String,
            kAudioSubTapExtraInputLatencyKey: 0,
            kAudioSubTapDriftCompensationKey: 0
        ]
        let aggDict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "PurahLiveAudioTap",
            kAudioAggregateDeviceUIDKey: "com.purah.audio.livetap.\(UUID().uuidString)",
            kAudioAggregateDeviceTapListKey: [subTapDict],
            kAudioAggregateDeviceTapAutoStartKey: 1,
            kAudioAggregateDeviceIsPrivateKey: 1
        ]
        var createdAggID: AudioObjectID = 0
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDict as CFDictionary, &createdAggID)
        guard aggStatus == 0 && createdAggID != 0 else {
            AudioHardwareDestroyProcessTap(createdTapID)
            self.tapID = 0
            return
        }
        self.aggDeviceID = createdAggID

        let detectedSampleRate = Self.queryNominalSampleRate(of: createdAggID) ?? 48_000.0
        let detectedOutputLatencyMs = Self.queryDefaultOutputLatencyMs()
        os_unfair_lock_lock(lock)
        self.activeSampleRate = detectedSampleRate
        self.dsp = AudioRhythmDSP(sampleRate: detectedSampleRate)
        self._autoHardwareLatencyMs = detectedOutputLatencyMs
        os_unfair_lock_unlock(lock)

        installDefaultOutputDeviceListenerLocked()

        var localProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&localProcID, createdAggID, nil) { [weak self] _, inInputData, _, _, _ in
            guard let self = self else { return }
            let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard !bufferList.isEmpty else { return }

            os_unfair_lock_lock(self.lock)
            var localDSP = self.dsp
            let sr = self.activeSampleRate
            os_unfair_lock_unlock(self.lock)

            let analysis: AudioRhythmDSP.FrameAnalysis
            let frameCount: Int

            // Properly downmix stereo/multi-channel PCM to mono before Biquad filtering so
            // interleaved [L, R, L, R] never double-clocks the IIR cutoff or injects L-R jitter.
            if bufferList.count == 1,
               let buf = bufferList.first,
               let ptr = buf.mData?.assumingMemoryBound(to: Float.self) {
                let channels = max(Int(buf.mNumberChannels), 1)
                let totalFloats = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                frameCount = totalFloats / channels
                if channels == 1 {
                    analysis = localDSP.processMonoFrames(count: frameCount) { idx in ptr[idx] }
                } else if channels == 2 {
                    analysis = localDSP.processMonoFrames(count: frameCount) { idx in
                        let base = idx &* 2
                        return (ptr[base] + ptr[base &+ 1]) * 0.5
                    }
                } else {
                    let invCh = 1.0 / Float(channels)
                    analysis = localDSP.processMonoFrames(count: frameCount) { idx in
                        let base = idx &* channels
                        var sum: Float = 0
                        for ch in 0..<channels {
                            sum += ptr[base &+ ch]
                        }
                        return sum * invCh
                    }
                }
            } else if bufferList.count >= 2,
                      let ptr0 = bufferList[0].mData?.assumingMemoryBound(to: Float.self),
                      let ptr1 = bufferList[1].mData?.assumingMemoryBound(to: Float.self) {
                // Non-interleaved (planar) stereo buffers
                let count0 = Int(bufferList[0].mDataByteSize) / MemoryLayout<Float>.size
                let count1 = Int(bufferList[1].mDataByteSize) / MemoryLayout<Float>.size
                frameCount = min(count0, count1)
                analysis = localDSP.processMonoFrames(count: frameCount) { idx in
                    (ptr0[idx] + ptr1[idx]) * 0.5
                }
            } else {
                return
            }

            let frameDurationMs = max((Double(frameCount) / max(sr, 8_000.0)) * 1_000.0, 2.0)

            os_unfair_lock_lock(self.lock)
            self.dsp = localDSP
            let cap = Self.ringCapacity
            self.levelRing[self.ringIndex] = analysis.level
            self.bassRing[self.ringIndex] = analysis.bass
            self.vocalRing[self.ringIndex] = analysis.vocal
            self.beatRing[self.ringIndex] = analysis.beat
            self.audibleRing[self.ringIndex] = analysis.isAudible

            let totalDelayMs = max(self._autoHardwareLatencyMs + self._latencyOffsetMs, 0.0)
            let delayFrames = min(max(Int(round(totalDelayMs / frameDurationMs)), 0), cap - 1)
            let readIdx = (self.ringIndex - delayFrames + cap) % cap
            self.ringIndex = (self.ringIndex + 1) % cap

            let effectiveLevel = self.levelRing[readIdx]
            let effectiveBass = self.bassRing[readIdx]
            let effectiveVocal = self.vocalRing[readIdx]
            let effectiveBeat = self.beatRing[readIdx]
            let effectiveAudible = self.audibleRing[readIdx]

            if effectiveAudible {
                self._silentFrames = 0
                self._hasLiveAudio = true
            } else {
                self._silentFrames += 1
                // Hold live flag across ~180ms of brief micro-pauses between beats/words
                if self._silentFrames > 18 {
                    self._hasLiveAudio = false
                }
            }

            // Smooth envelopes on the audio thread
            self._peak = max(effectiveLevel, self._peak * 0.84)
            self._bass = max(effectiveBass, self._bass * 0.80)
            self._vocal = max(effectiveVocal, self._vocal * 0.82)
            self._beatPulse = max(effectiveBeat, self._beatPulse * 0.78)
            self._rms = max(analysis.rms, self._rms * 0.82)

            // Peak-hold latch so 30fps UI reads capture 100% of 10ms onsets
            if effectiveLevel > self._latchedPeak { self._latchedPeak = effectiveLevel }
            if effectiveBass > self._latchedBass { self._latchedBass = effectiveBass }
            if effectiveVocal > self._latchedVocal { self._latchedVocal = effectiveVocal }
            if effectiveBeat > self._latchedBeat { self._latchedBeat = effectiveBeat }
            os_unfair_lock_unlock(self.lock)
        }

        guard ioStatus == 0, let validProc = localProcID else {
            removeDefaultOutputDeviceListenerLocked()
            AudioHardwareDestroyAggregateDevice(createdAggID)
            AudioHardwareDestroyProcessTap(createdTapID)
            self.aggDeviceID = 0
            self.tapID = 0
            return
        }
        self.procID = validProc
        AudioDeviceStart(createdAggID, validProc)
        isRunning = true
    }

    private func stopLocked() {
        guard isRunning else { return }
        isRunning = false
        removeDefaultOutputDeviceListenerLocked()
        if let proc = procID, aggDeviceID != 0 {
            AudioDeviceStop(aggDeviceID, proc)
            AudioDeviceDestroyIOProcID(aggDeviceID, proc)
            procID = nil
        }
        if aggDeviceID != 0 {
            AudioHardwareDestroyAggregateDevice(aggDeviceID)
            aggDeviceID = 0
        }
        if tapID != 0 {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = 0
        }
        os_unfair_lock_lock(lock)
        _peak = 0.0
        _bass = 0.0
        _vocal = 0.0
        _beatPulse = 0.0
        _rms = 0.0
        _hasLiveAudio = false
        _latchedPeak = 0.0
        _latchedBass = 0.0
        _latchedVocal = 0.0
        _latchedBeat = 0.0
        _silentFrames = 0
        dsp.reset()
        levelRing = Array(repeating: 0.0, count: Self.ringCapacity)
        bassRing = Array(repeating: 0.0, count: Self.ringCapacity)
        vocalRing = Array(repeating: 0.0, count: Self.ringCapacity)
        beatRing = Array(repeating: 0.0, count: Self.ringCapacity)
        audibleRing = Array(repeating: false, count: Self.ringCapacity)
        ringIndex = 0
        os_unfair_lock_unlock(lock)
    }

    // MARK: - CoreAudio Output Pipeline Latency Inspection

    private func installDefaultOutputDeviceListenerLocked() {
        guard defaultOutputListenerBlock == nil else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let updatedLatencyMs = Self.queryDefaultOutputLatencyMs()
            os_unfair_lock_lock(self.lock)
            self._autoHardwareLatencyMs = updatedLatencyMs
            os_unfair_lock_unlock(self.lock)
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            DispatchQueue.global(qos: .utility),
            block
        )
        if status == noErr {
            defaultOutputListenerBlock = block
        }
    }

    private func removeDefaultOutputDeviceListenerLocked() {
        guard let block = defaultOutputListenerBlock else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            DispatchQueue.global(qos: .utility),
            block
        )
        defaultOutputListenerBlock = nil
    }

    private static func queryNominalSampleRate(of deviceID: AudioObjectID) -> Double? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate) == noErr,
              rate.isFinite, rate >= 8_000.0 else {
            return nil
        }
        return rate
    }

    /// Queries the default macOS audio output device's total render pipeline latency
    /// (device latency + safety offset + output stream latency + buffer frame size) in ms.
    /// Aligns the pre-output process tap with what actually reaches speakers or AirPods.
    private static func queryDefaultOutputLatencyMs() -> Double {
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var devSize = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &devAddr,
            0,
            nil,
            &devSize,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return 0.0
        }

        let sampleRate = queryNominalSampleRate(of: deviceID) ?? 48_000.0

        func readUInt32(_ selector: AudioObjectPropertySelector, on objectID: AudioObjectID, scope: AudioObjectPropertyScope) -> UInt32 {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectHasProperty(objectID, &addr) else { return 0 }
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value) == noErr ? value : 0
        }

        let deviceLatency = readUInt32(kAudioDevicePropertyLatency, on: deviceID, scope: kAudioDevicePropertyScopeOutput)
        let safetyOffset = readUInt32(kAudioDevicePropertySafetyOffset, on: deviceID, scope: kAudioDevicePropertyScopeOutput)
        let bufferFrames = readUInt32(kAudioDevicePropertyBufferFrameSize, on: deviceID, scope: kAudioDevicePropertyScopeOutput)

        var streamLatency: UInt32 = 0
        var streamsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamsSize: UInt32 = 0
        if AudioObjectGetPropertyDataSize(deviceID, &streamsAddr, 0, nil, &streamsSize) == noErr,
           streamsSize >= UInt32(MemoryLayout<AudioObjectID>.size) {
            let count = Int(streamsSize) / MemoryLayout<AudioObjectID>.size
            var streamIDs = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
            if AudioObjectGetPropertyData(deviceID, &streamsAddr, 0, nil, &streamsSize, &streamIDs) == noErr,
               let firstStream = streamIDs.first, firstStream != kAudioObjectUnknown {
                streamLatency = readUInt32(kAudioStreamPropertyLatency, on: firstStream, scope: kAudioObjectPropertyScopeGlobal)
            }
        }

        let totalFrames = Double(deviceLatency) + Double(safetyOffset) + Double(streamLatency) + Double(bufferFrames)
        let latencyMs = (totalFrames / sampleRate) * 1_000.0
        guard latencyMs.isFinite else { return 0.0 }
        return min(max(latencyMs, 0.0), 350.0)
    }
}
