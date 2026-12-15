import Accelerate
import AppKit
import AVFoundation
import CoreImage
import CoreMedia
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

private struct SampleBufferBox: @unchecked Sendable { let buffer: CMSampleBuffer }
private struct RecordingImageFrame: @unchecked Sendable { let image: CGImage; let presentationTime: CMTime }
private let recordingSyntheticFrameDuration = CMTime(value: 1, timescale: 10)

/// Serializes `AVAssetWriter` video, system-audio, and microphone appends.
private final class RecordingEngine: @unchecked Sendable {
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemAudioInput: AVAssetWriterInput?
    private let microphoneInput: AVAssetWriterInput?
    private let url: URL
    private let width: Int
    private let height: Int
    private let profile: MovieRecordingProfile
    private let videoSettings: [String: Any]
    private let queue = DispatchQueue(label: "com.zoomitmac.recorder.writer")
    private var sessionStarted = false
    private var pauseTimeline = RecordingPauseTimeline()
    private var lastObservedSourceSeconds: TimeInterval?
    private var lastVideoPresentationTime: CMTime?
    private var lastVideoDuration: CMTime = recordingSyntheticFrameDuration
    private var wroteVideoFrame = false
    private var finished = false
    private var notifiedWriterFailure = false
    var onWriterFailure: (@Sendable (Error) -> Void)?

    init(url: URL, width: Int, height: Int, systemAudio: Bool, microphone: Bool,
         profile: MovieRecordingProfile = RecordingOutputStrategy.defaultMovieProfile) throws {
        self.url = url; self.width = width; self.height = height; self.profile = profile
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: profile.avFileType)
        writer.movieFragmentInterval = CMTime(seconds: RecordingFragmentPolicy.movieFragmentIntervalSeconds, preferredTimescale: 600)
        let bitRate = max(2_000_000, min(width * height * 10, 20_000_000))
        videoSettings = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate]
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw ScreenCaptureError.recordingFailed }
        writer.add(videoInput)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: profile.audioSampleRate,
            AVNumberOfChannelsKey: profile.audioChannelCount, AVEncoderBitRateKey: profile.audioBitRate
        ]
        let w = writer
        func addAudioInput(_ enabled: Bool) -> AVAssetWriterInput? {
            guard enabled else { return nil }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            guard w.canAdd(input) else { return nil }
            w.add(input)
            return input
        }
        systemAudioInput = addAudioInput(systemAudio)
        microphoneInput = addAudioInput(microphone)
    }

    func startWriting() async {
        await withCheckedContinuation { cont in queue.async { self.writer.startWriting(); cont.resume() } }
    }

    func waitForQueuedAppends() async {
        await withCheckedContinuation { cont in queue.async { cont.resume() } }
    }

    func setPaused(_ paused: Bool) {
        let hostTime = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        queue.async {
            let sourceTime = self.lastObservedSourceSeconds.map { max($0, hostTime) } ?? hostTime
            _ = paused ? self.pauseTimeline.pause(atSourceTime: sourceTime) : self.pauseTimeline.resume(atSourceTime: sourceTime)
        }
    }

    func appendVideo(_ box: SampleBufferBox) {
        queue.async {
            guard !self.finished else { return }
            if self.writer.status == .failed { self.notifyWriterFailureOnce(); return }
            guard self.writer.status == .writing, self.videoInput.isReadyForMoreMediaData,
                  let retimed = self.retimedVideoSampleBuffer(box.buffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(retimed)
            // Enforce strict monotonic PTS so out-of-order async overlay probes never fail AVAssetWriter.
            if let last = self.lastVideoPresentationTime, CMTimeCompare(pts, last) <= 0 { return }
            self.startSessionIfNeeded(at: pts)
            self.recordVideoAppend(self.videoInput.append(retimed), sampleBuffer: retimed)
            if self.writer.status == .failed { self.notifyWriterFailureOnce() }
        }
    }

    func cancelAndDiscard() {
        queue.async {
            guard !self.finished else { return }
            self.finished = true
            self.writer.cancelWriting()
            try? FileManager.default.removeItem(at: self.url)
        }
    }

    private func notifyWriterFailureOnce() {
        guard !notifiedWriterFailure else { return }
        notifiedWriterFailure = true
        let err = writer.error ?? ScreenCaptureError.recordingFailed
        onWriterFailure?(err)
    }

    func appendVideoImage(_ frame: RecordingImageFrame) {
        queue.async { self.appendImage(frame, atEnd: false) }
    }

    func appendVideoImageIfNeeded(_ frame: RecordingImageFrame) {
        queue.async { guard !self.wroteVideoFrame else { return }; self.appendImage(frame, atEnd: false) }
    }

    func appendVideoImageAtEnd(_ frame: RecordingImageFrame) {
        queue.async { self.appendImage(frame, atEnd: true) }
    }

    func appendBlackVideoFrameIfNeeded(presentationTime: CMTime) {
        queue.async {
            guard !self.finished, !self.wroteVideoFrame, let black = self.makeBlackImage() else { return }
            self.appendImage(RecordingImageFrame(image: black, presentationTime: presentationTime), atEnd: false)
        }
    }

    func appendSystemAudio(_ box: SampleBufferBox) {
        queue.async { self.appendAudio(box.buffer, to: self.systemAudioInput, applyLimiter: false) }
    }

    func appendMicrophone(_ box: SampleBufferBox, sourceClock: CMClock? = nil) {
        queue.async { self.appendAudio(box.buffer, to: self.microphoneInput, applyLimiter: true, sourceClock: sourceClock) }
    }

    func finish(completion: @escaping @Sendable (URL?) -> Void) {
        queue.async {
            guard !self.finished else { completion(nil); return }
            self.finished = true
            if self.writer.status == .failed {
                // Never overwrite a failed recording (e.g. disk full) with a fake 0.1s black movie.
                completion(nil)
                return
            }
            guard self.sessionStarted, self.wroteVideoFrame else {
                self.writer.cancelWriting()
                self.writeFallbackMovie(completion: completion)
                return
            }
            if let endTime = self.endSessionTime() { self.writer.endSession(atSourceTime: endTime) }
            self.videoInput.markAsFinished()
            self.systemAudioInput?.markAsFinished()
            self.microphoneInput?.markAsFinished()
            self.writer.finishWriting {
                if self.writer.status == .completed { completion(self.url) }
                else { completion(nil) }
            }
        }
    }

    private func appendImage(_ frame: RecordingImageFrame, atEnd: Bool) {
        guard !finished else { return }
        if writer.status == .failed { notifyWriterFailureOnce(); return }
        guard writer.status == .writing, videoInput.isReadyForMoreMediaData,
              var pts = activePresentationTime(for: frame.presentationTime) else { return }
        if let last = lastVideoPresentationTime {
            if atEnd {
                let minNext = CMTimeAdd(last, recordingSyntheticFrameDuration)
                if CMTimeCompare(pts, minNext) < 0 { pts = minNext }
            } else if CMTimeCompare(pts, last) <= 0 {
                return
            }
        }
        guard let sample = makeSampleBuffer(from: frame.image, presentationTime: pts, duration: recordingSyntheticFrameDuration) else { return }
        startSessionIfNeeded(at: pts)
        recordVideoAppend(videoInput.append(sample), sampleBuffer: sample)
        if writer.status == .failed { notifyWriterFailureOnce() }
    }

    private func appendAudio(_ rawBuffer: CMSampleBuffer, to input: AVAssetWriterInput?, applyLimiter: Bool, sourceClock: CMClock? = nil) {
        guard !finished else { return }
        if writer.status == .failed { notifyWriterFailureOnce(); return }
        guard writer.status == .writing, let input, input.isReadyForMoreMediaData,
              sessionStarted, hasNonZeroAudioSamples(rawBuffer) else { return }
        let prepared = applyLimiter ? (limitedMicrophoneSampleBuffer(rawBuffer) ?? rawBuffer) : rawBuffer
        guard let retimed = retimedAudioSampleBuffer(prepared, sourceClock: sourceClock) else { return }
        _ = input.append(retimed)
        if writer.status == .failed { notifyWriterFailureOnce() }
    }

    private func startSessionIfNeeded(at time: CMTime) {
        guard !sessionStarted else { return }
        writer.startSession(atSourceTime: time)
        sessionStarted = true
    }

    private func recordVideoAppend(_ appended: Bool, sampleBuffer: CMSampleBuffer) {
        guard appended else { return }
        wroteVideoFrame = true
        lastVideoPresentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        lastVideoDuration = effectiveDuration(for: sampleBuffer)
    }

    private func activePresentationTime(for sourceTime: CMTime) -> CMTime? {
        let secs = CMTimeGetSeconds(sourceTime)
        guard secs.isFinite else { return nil }
        lastObservedSourceSeconds = max(lastObservedSourceSeconds ?? secs, secs)
        guard let mapped = try? pauseTimeline.presentationTime(forSourceTime: secs) else { return nil }
        let timescale = sourceTime.timescale > 0 ? sourceTime.timescale : 600
        return CMTime(seconds: mapped, preferredTimescale: timescale)
    }

    private func retimedVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        guard let pts = activePresentationTime(for: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) else { return nil }
        var timing = CMSampleTimingInfo(duration: effectiveDuration(for: sampleBuffer), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var retimed: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer,
                                                    sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &retimed) == noErr else { return nil }
        return retimed
    }

    private func retimedAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer, sourceClock: CMClock? = nil) -> CMSampleBuffer? {
        let orig = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let hostPTS: CMTime
        if let sourceClock {
            let converted = CMSyncConvertTime(orig, from: sourceClock, to: CMClockGetHostTimeClock())
            hostPTS = (converted.isValid && converted.isNumeric) ? converted : orig
        } else {
            hostPTS = orig
        }
        guard let mapped = activePresentationTime(for: hostPTS) else { return nil }
        let offset = CMTimeSubtract(mapped, orig)
        guard offset.isValid, offset.isNumeric, var timings = sampleTimings(of: sampleBuffer) else { return nil }
        for i in timings.indices {
            if timings[i].presentationTimeStamp.isValid { timings[i].presentationTimeStamp = CMTimeAdd(timings[i].presentationTimeStamp, offset) }
            timings[i].decodeTimeStamp = .invalid
        }
        var retimed: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer,
                                                    sampleTimingEntryCount: timings.count, sampleTimingArray: &timings, sampleBufferOut: &retimed) == noErr else { return nil }
        return retimed
    }

    private func sampleTimings(of sampleBuffer: CMSampleBuffer) -> [CMSampleTimingInfo]? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr, count > 0 else { return nil }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count) == noErr else { return nil }
        return timings
    }

    private func copyBlockData(from sampleBuffer: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        return status == noErr ? data : nil
    }

    private func withZeroCopyBlockBytes<R>(
        from sampleBuffer: CMSampleBuffer,
        _ body: (UnsafeRawBufferPointer) -> R
    ) -> R? {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let totalLength = CMBlockBufferGetDataLength(block)
        guard totalLength > 0 else { return nil }
        var lengthAtOffset: Int = 0
        var dataPointer: UnsafeMutablePointer<CChar>?
        if CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &lengthAtOffset, totalLengthOut: nil, dataPointerOut: &dataPointer) == noErr,
           let dataPointer, lengthAtOffset >= totalLength {
            return body(UnsafeRawBufferPointer(start: dataPointer, count: totalLength))
        }
        guard let copied = copyBlockData(from: sampleBuffer) else { return nil }
        return copied.withUnsafeBytes(body)
    }

    private func limitedMicrophoneSampleBuffer(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBitsPerChannel == 32,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return sampleBuffer }
        let knee: Float = 0.98
        // Zero-copy vectorized fast path: 99.9% of audio packets have peak <= 0.98 and finite samples.
        let needsLimiting = withZeroCopyBlockBytes(from: sampleBuffer) { raw -> Bool in
            let samples = raw.bindMemory(to: Float.self)
            guard let base = samples.baseAddress, !samples.isEmpty else { return false }
            var peak: Float = 0
            vDSP_maxmgv(base, 1, &peak, vDSP_Length(samples.count))
            return !peak.isFinite || peak > knee
        } ?? false
        guard needsLimiting, var data = copyBlockData(from: sampleBuffer) else { return sampleBuffer }
        var limited = false
        data.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Float.self)
            for i in samples.indices {
                let s = samples[i]
                if !s.isFinite { samples[i] = 0; limited = true; continue }
                let mag = abs(s)
                if mag > knee {
                    let excess = mag - knee
                    let softened = knee + (1 - knee) * (excess / (excess + 1))
                    samples[i] = s < 0 ? -softened : softened
                    limited = true
                }
            }
        }
        guard limited, var timings = sampleTimings(of: sampleBuffer) else { return sampleBuffer }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: data.count, flags: 0, blockBufferOut: &block) == noErr,
              let block else { return sampleBuffer }
        let replaced = data.withUnsafeBytes { raw in
            raw.baseAddress.map { CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) } ?? kCMBlockBufferBadPointerParameterErr
        }
        guard replaced == noErr else { return sampleBuffer }
        var out: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: desc,
                                        sampleCount: CMSampleBufferGetNumSamples(sampleBuffer), sampleTimingEntryCount: timings.count,
                                        sampleTimingArray: &timings, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &out) == noErr else { return sampleBuffer }
        return out
    }

    private func hasNonZeroAudioSamples(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              CMFormatDescriptionGetMediaType(desc) == kCMMediaType_Audio else { return true }
        return withZeroCopyBlockBytes(from: sampleBuffer) { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for w in words where w != 0 { return true }
            let remStart = words.count * MemoryLayout<UInt64>.stride
            for i in remStart..<raw.count where raw[i] != 0 { return true }
            return false
        } ?? false
    }

    private func effectiveDuration(for sampleBuffer: CMSampleBuffer) -> CMTime {
        let d = CMSampleBufferGetDuration(sampleBuffer)
        return (d.isValid && d.isNumeric && CMTimeCompare(d, .zero) > 0) ? d : recordingSyntheticFrameDuration
    }

    private func endSessionTime() -> CMTime? {
        guard let last = lastVideoPresentationTime else { return nil }
        let end = CMTimeAdd(last, lastVideoDuration)
        return end.isValid && end.isNumeric ? end : nil
    }

    private func makeSampleBuffer(from image: CGImage, presentationTime: CMTime, duration: CMTime = .invalid) -> CMSampleBuffer? {
        let attrs: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess, let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, []); defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let colorSpace = SharedGPUContext.preferredColorSpace(for: image)
        guard let base = CVPixelBufferGetBaseAddress(pb),
              let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: colorSpace, bitmapInfo: bitmapInfo) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var desc: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &desc) == noErr, let desc else { return nil }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: presentationTime, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: desc, sampleTiming: &timing, sampleBufferOut: &sb) == noErr else { return nil }
        return sb
    }

    private func makeBlackImage() -> CGImage? {
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo) else { return nil }
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private func writeFallbackMovie(completion: @escaping @Sendable (URL?) -> Void) {
        try? FileManager.default.removeItem(at: url)
        do {
            let fallback = try AVAssetWriter(outputURL: url, fileType: profile.avFileType)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            input.expectsMediaDataInRealTime = false
            guard fallback.canAdd(input), let black = makeBlackImage() else { completion(nil); return }
            fallback.add(input); fallback.startWriting(); fallback.startSession(atSourceTime: .zero)
            guard let sb = makeSampleBuffer(from: black, presentationTime: .zero, duration: recordingSyntheticFrameDuration), input.append(sb) else {
                fallback.cancelWriting(); completion(nil); return
            }
            fallback.endSession(atSourceTime: recordingSyntheticFrameDuration)
            input.markAsFinished()
            nonisolated(unsafe) let w = fallback
            fallback.finishWriting { completion(w.status == .completed ? self.url : nil) }
        } catch { completion(nil) }
    }
}

private final class RecordingStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    private let engine: RecordingEngine
    private let overlayFrameProvider: (@MainActor @Sendable () -> CGImage?)?
    private let rawFrameDecorationNeeded: (@MainActor @Sendable () -> Bool)?
    private let rawFrameDecorator: (@MainActor @Sendable (CGImage) -> CGImage?)?
    private let lock = NSLock()
    private var overlayActive = false
    private var overlayPending = false
    private var lastProbeTime: CMTime?
    private var lastOverlayTime: CMTime?
    private static let overlayInterval = CMTime(value: 1, timescale: 10)
    private static let probeInterval = CMTime(value: 1, timescale: 4)

    init(engine: RecordingEngine, overlayFrameProvider: (@MainActor @Sendable () -> CGImage?)?,
         rawFrameDecorationNeeded: (@MainActor @Sendable () -> Bool)? = nil,
         rawFrameDecorator: (@MainActor @Sendable (CGImage) -> CGImage?)? = nil) {
        self.engine = engine; self.overlayFrameProvider = overlayFrameProvider
        self.rawFrameDecorationNeeded = rawFrameDecorationNeeded; self.rawFrameDecorator = rawFrameDecorator
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard let att = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  (att.first?[.status] as? Int) == SCFrameStatus.complete.rawValue else { return }
            let box = SampleBufferBox(buffer: sampleBuffer)
            guard overlayFrameProvider != nil || rawFrameDecorator != nil else { engine.appendVideo(box); return }
            handleScreenFrame(box, presentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        case .audio: engine.appendSystemAudio(SampleBufferBox(buffer: sampleBuffer))
        default:
            if #available(macOS 15.0, *), type == .microphone { engine.appendMicrophone(SampleBufferBox(buffer: sampleBuffer)) }
        }
    }

    private func handleScreenFrame(_ box: SampleBufferBox, presentationTime: CMTime) {
        lock.lock()
        if !overlayActive {
            let due = lastProbeTime.map { CMTimeCompare(CMTimeSubtract(presentationTime, $0), Self.probeInterval) >= 0 } ?? true
            let probe = !overlayPending && due
            if probe { overlayPending = true; lastProbeTime = presentationTime }
            lock.unlock()
            if probe { dispatchOverlay(box, at: presentationTime) } else { engine.appendVideo(box) }
            return
        }
        let tooSoon = lastOverlayTime.map { CMTimeCompare(CMTimeSubtract(presentationTime, $0), Self.overlayInterval) < 0 } ?? false
        if overlayPending || tooSoon { lock.unlock(); return }
        overlayPending = true
        lock.unlock()
        dispatchOverlay(box, at: presentationTime)
    }

    private func dispatchOverlay(_ box: SampleBufferBox, at pts: CMTime) {
        Task { @MainActor in
            let img: CGImage?
            if let o = self.overlayFrameProvider?() { img = o }
            else if self.rawFrameDecorationNeeded?() == true, let dec = self.rawFrameDecorator, let pb = CMSampleBufferGetImageBuffer(box.buffer) {
                let ci = CIImage(cvImageBuffer: pb)
                let colorSpace = SharedGPUContext.preferredColorSpace(for: ci)
                img = SharedGPUContext.renderCGImage(ci, from: ci.extent, colorSpace: colorSpace).flatMap(dec)
            } else { img = nil }
            if let img { self.engine.appendVideoImage(RecordingImageFrame(image: img, presentationTime: pts)) }
            else { self.engine.appendVideo(box) }
            self.lock.withLock {
                self.overlayActive = img != nil; self.overlayPending = false
                if img != nil { self.lastOverlayTime = pts }
            }
        }
    }

    func waitForPendingOverlayFrame() async {
        guard overlayFrameProvider != nil || rawFrameDecorator != nil else { return }
        for _ in 0..<60 {
            if !lock.withLock({ overlayPending }) { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor func appendFinalOverlayFrameIfNeeded(presentationTime: CMTime) {
        if let img = overlayFrameProvider?() { engine.appendVideoImageIfNeeded(RecordingImageFrame(image: img, presentationTime: presentationTime)) }
    }

    func notifyOverlayPresentationStarted() {
        lock.lock(); overlayActive = true; lastOverlayTime = nil; lock.unlock()
    }
}

private final class RecordingMicOutput: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let engine: RecordingEngine
    private let sourceClock: CMClock?
    init(engine: RecordingEngine, sourceClock: CMClock?) {
        self.engine = engine
        self.sourceClock = sourceClock
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        engine.appendMicrophone(SampleBufferBox(buffer: sampleBuffer), sourceClock: sourceClock)
    }
}

@MainActor private final class RecordingBorderView: NSView {
    var region: CGRect?
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setStrokeColor(NSColor.systemOrange.cgColor); ctx.setLineWidth(6)
        ctx.stroke((region ?? bounds).insetBy(dx: 3, dy: 3))
    }
}

@MainActor
final class RecordingController: NSObject, SCStreamDelegate {
    private let captureService: ScreenCaptureService
    private let windowCaptureService: WindowCaptureService
    private let displayManager: DisplayManager
    private let permissionService: PermissionService
    private let settingsStore: SettingsStore
    private let permissionRelaunchCoordinator: PermissionRelaunchCoordinator?
    private let screenRecordingPermissionArbiter: PermissionFlowArbiter
    private let preflightProvider: SystemRecordingPreflightProvider
    private let preflightWindowController: RecordingPreflightWindowController
    private let recoverySession: RecordingRecoverySession
    private let movieProfile = RecordingOutputStrategy.defaultMovieProfile

    private(set) var isRecording = false
    private(set) var isPaused = false
    private var isStartingRecording = false
    private var isStoppingRecording = false
    private var isFinalizingRecording = false
    private var onStateChange: ((Bool) -> Void)?
    var onWillShowSaveDialog: (() -> Void)?

    private var stream: SCStream?
    private var streamOutput: RecordingStreamOutput?
    private var micOutput: RecordingMicOutput?
    private var captureSession: AVCaptureSession?
    private var engine: RecordingEngine?
    private var borderWindow: NSWindow?
    private var fallbackDisplay: DisplayDescriptor?
    private var fallbackSourceRect: CGRect?
    private let webcam: WebcamOverlayController
    private let inputOverlay = RecordingInputOverlayController()
    private let sampleQueue = DispatchQueue(label: "com.zoomitmac.recorder.samples")
    private var clipEditor: VideoClipEditorController?
    private var recordingResult: RecordingResultController?
    var overlayFrameProvider: (@MainActor @Sendable (CGRect?) -> CGImage?)?

    init(captureService: ScreenCaptureService, windowCaptureService: WindowCaptureService,
         displayManager: DisplayManager, permissionService: PermissionService,
         settingsStore: SettingsStore, permissionRelaunchCoordinator: PermissionRelaunchCoordinator? = nil,
         screenRecordingPermissionArbiter: PermissionFlowArbiter = PermissionFlowArbiter(),
         preflightProvider: SystemRecordingPreflightProvider, preflightWindowController: RecordingPreflightWindowController,
         recoveryStore: RecordingRecoveryStoring) {
        self.windowCaptureService = windowCaptureService
        self.captureService = captureService; self.displayManager = displayManager; self.permissionService = permissionService
        self.settingsStore = settingsStore; self.permissionRelaunchCoordinator = permissionRelaunchCoordinator
        self.screenRecordingPermissionArbiter = screenRecordingPermissionArbiter
        self.preflightProvider = preflightProvider; self.preflightWindowController = preflightWindowController
        self.recoverySession = RecordingRecoverySession(store: recoveryStore)
        self.webcam = WebcamOverlayController(permissionService: permissionService, permissionArbiter: screenRecordingPermissionArbiter)
    }

    var webcamWindowNumberForScreenCaptureExclusion: Int? { webcam.windowNumber }

    func toggle(scope: RecordingScope, onStateChange: @escaping (Bool) -> Void) {
        if isStoppingRecording || isFinalizingRecording || isStartingRecording || clipEditor != nil || recordingResult != nil {
            AppPresentation.beep()
        } else if isRecording {
            stop()
        } else {
            self.onStateChange = onStateChange
            start(scope: scope)
        }
    }

    @discardableResult
    func togglePause() -> RecordingPauseCommandEffect {
        let state: RecordingRuntimeState = (isFinalizingRecording || isStoppingRecording) ? .finalizing
            : (isStartingRecording ? .preparing : (isPaused ? .paused : .recording))
        let effect = RecordingPauseCommandPolicy.effect(state: state)
        guard isRecording, effect == .pause || effect == .resume else { AppPresentation.beep(); return .reject }
        do { try recoverySession.setPhase(effect == .pause ? .paused : .recording) } catch { presentError(error); return .reject }
        isPaused = (effect == .pause)
        engine?.setPaused(isPaused)
        return effect
    }

    private func start(scope: RecordingScope) {
        guard ScreenRecordingPrompt.ensureGranted(permissionService, permissionRelaunchCoordinator: permissionRelaunchCoordinator,
                                                  permissionArbiter: screenRecordingPermissionArbiter) else { return }
        guard let display = displayManager.activeDisplay() else { AppPresentation.beep(); return }
        isStartingRecording = true
        switch scope {
        case .windowAtPointer:
            do {
                let window = try windowCaptureService.recordingWindow(on: display)
                beginCapture(display: display, target: .window(windowID: window.windowID), windows: [window])
            } catch {
                isStartingRecording = false
                presentError(error)
            }
        case .region:
            selectRegion(on: display) { [weak self] rect in
                guard let self else { return }
                guard let rect else { self.isStartingRecording = false; return }
                self.beginCapture(display: display, target: .region(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
            }
        case .fullScreen:
            beginCapture(display: display, target: .fullScreen(displayID: display.id))
        }
    }

    private func beginCapture(display: DisplayDescriptor, target: RecordingTarget, windows: [RecordingWindowDescriptor] = []) {
        let plan: RecordingCaptureRequestPlan
        do { plan = try RecordingCaptureRequestPlanner.plan(target: target, displays: [display], windows: windows) }
        catch { isStartingRecording = false; presentError(error); return }

        let settings = settingsStore.load()
        let targetName: String
        switch target {
        case .fullScreen: targetName = AppLocalization.string("recording.target.display", defaultValue: "Display")
        case .region: targetName = AppLocalization.string("recording.target.selected_region", defaultValue: "Selected Region")
        case .window:
            let label = AppLocalization.string("recording.target.selected_window", defaultValue: "Selected Window")
            let app = plan.window.flatMap { NSRunningApplication(processIdentifier: $0.ownerProcessID)?.localizedName }
            targetName = label + (app.map { " · " + $0 } ?? "")
        }
        let preflight = RecordingPreflightPlanner.plan(preflightProvider.input(targetName: targetName, targetAvailable: true, settings: settings))
        preflightWindowController.present(
            preflight, audioSelection: RecordingPreflightAudioSelection(settings: settings),
            onProceed: { [weak self] sel in self?.beginCaptureAfterPreflight(display: display, plan: plan, audioSelection: sel) },
            onCancel: { [weak self] in self?.isStartingRecording = false; self?.onStateChange?(false) }
        )
    }

    private func beginCaptureAfterPreflight(display: DisplayDescriptor, plan: RecordingCaptureRequestPlan, audioSelection: RecordingPreflightAudioSelection) {
        var settings = settingsStore.load()
        audioSelection.apply(to: &settings)
        settingsStore.save(settings)
        if audioSelection.microphone {
            switch permissionService.microphoneStatus() {
            case .granted: break
            case .notDetermined:
                guard screenRecordingPermissionArbiter.beginFlow(.microphone) else {
                    isStartingRecording = false; onStateChange?(false); return
                }
                permissionService.requestMicrophoneAccess { [weak self] in
                    guard let self else { return }
                    self.screenRecordingPermissionArbiter.endFlow()
                    if self.permissionService.microphoneStatus() == .granted { self.beginCaptureAfterAudioPermission(display: display, plan: plan) }
                    else { self.isStartingRecording = false; self.onStateChange?(false) }
                }
                return
            case .denied:
                isStartingRecording = false; onStateChange?(false); permissionService.openMicrophoneSettings(); return
            }
        }
        beginCaptureAfterAudioPermission(display: display, plan: plan)
    }

    private func beginCaptureAfterAudioPermission(display: DisplayDescriptor, plan: RecordingCaptureRequestPlan) {
        // Only a display recording may append a desktop snapshot when stopping.
        fallbackDisplay = plan.allowsDisplayFrames ? display : nil
        fallbackSourceRect = plan.sourceRect
        if plan.allowsDisplayFrames { showBorder(display: display, region: plan.sourceRect) }
        Task { @MainActor in
            do {
                await self.webcam.start(settings: self.settingsStore.load(), area: self.recordedArea(display: display, region: plan.presentationRect))
                try await self.startStreaming(display: display, plan: plan)
                self.isStartingRecording = false; self.isRecording = true; self.isPaused = false
                self.onStateChange?(true)
            } catch {
                self.isStartingRecording = false; self.cleanup(); self.presentError(error); self.onStateChange?(false)
            }
        }
    }

    private func showBorder(display: DisplayDescriptor, region: CGRect?) {
        let w = NSWindow(contentRect: display.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        w.backgroundColor = .clear; w.isOpaque = false; w.ignoresMouseEvents = true
        w.sharingType = .none; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]; w.isReleasedWhenClosed = false
        let view = RecordingBorderView(frame: CGRect(origin: .zero, size: display.frame.size))
        view.region = region; w.contentView = view; AppPresentation.presentFloatingPanel(w)
        borderWindow = w
    }

    private func hideBorder() { borderWindow?.orderOut(nil); borderWindow = nil }

    private func recordedArea(display: DisplayDescriptor, region: CGRect?) -> CGRect {
        guard let region else { return display.frame }
        return CGRect(x: display.frame.minX + region.minX, y: display.frame.minY + display.frame.height - region.maxY,
                      width: region.width, height: region.height)
    }

    private func startStreaming(display: DisplayDescriptor, plan: RecordingCaptureRequestPlan) async throws {
        let settings = settingsStore.load()
        let content = try await DisplayCaptureEngine.shared.shareableContent(
            excludingDesktopWindows: false, forceRefresh: !plan.allowsDisplayFrames
        )
        let filter: SCContentFilter
        switch plan.filter {
        case .display(let id, let excluded):
            guard let scDisplay = content.displays.first(where: { $0.displayID == id }) else { throw ScreenCaptureError.displayNotFound }
            filter = SCContentFilter(display: scDisplay, excludingWindows: content.windows.filter { excluded.contains($0.windowID) })
        case .window(let id):
            guard let window = plan.window, window.windowID == id,
                  let win = content.windows.first(where: {
                      window.matches(id: $0.windowID, owner: $0.owningApplication?.processID, isOnScreen: $0.isOnScreen)
                  }) else { throw RecordingCaptureRequestPlanError.windowNotFound(id) }
            filter = SCContentFilter(desktopIndependentWindow: win)
        }

        let cfg = SCStreamConfiguration()
        if let rect = plan.sourceRect { cfg.sourceRect = rect }
        if !plan.allowsDisplayFrames { cfg.ignoreShadowsSingleWindow = true }
        cfg.width = plan.pixelWidth; cfg.height = plan.pixelHeight; cfg.showsCursor = plan.showsCursor
        cfg.pixelFormat = kCVPixelFormatType_32BGRA; cfg.sampleRate = movieProfile.audioSampleRate
        cfg.channelCount = movieProfile.audioChannelCount
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: overlayFrameProvider == nil ? 60 : 30)
        cfg.queueDepth = 5
        if settings.recordSystemAudio { cfg.capturesAudio = true }
        let wantsMic = settings.recordMicrophone && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(RecordingFileNaming.temporaryMovieFilename(profile: movieProfile))
        try recoverySession.start(temporaryURL: url)
        let engine = try RecordingEngine(url: url, width: plan.pixelWidth, height: plan.pixelHeight,
                                         systemAudio: settings.recordSystemAudio, microphone: wantsMic, profile: movieProfile)
        engine.onWriterFailure = { [weak self] _ in
            Task { @MainActor [weak self] in self?.stop() }
        }
        await engine.startWriting()
        self.engine = engine

        let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
        let rect = plan.presentationRect
        let displayOverlay = plan.allowsDisplayFrames ? overlayFrameProvider : nil
        let output = RecordingStreamOutput(
            engine: engine,
            overlayFrameProvider: displayOverlay.map { provider in
                { @MainActor @Sendable in
                    guard let img = provider(rect) else { return nil }
                    let base = self.webcam.recordingSnapshot().map { self.composite($0, over: img, display: display, sourceRect: rect) } ?? img
                    return self.inputOverlay.compositeIfActive(over: base) ?? base
                }
            },
            rawFrameDecorationNeeded: { @MainActor @Sendable in
                self.inputOverlay.hasActivePresentation() || (plan.window != nil && self.webcam.windowNumber != nil)
            },
            rawFrameDecorator: { @MainActor @Sendable img in
                // Single-window filters exclude the floating webcam. Composite it over
                // the filtered frame, never over a screenshot of the surrounding desktop.
                let camera = plan.window == nil ? nil : self.webcam.recordingSnapshot()
                let base = camera.map { self.composite($0, over: img, display: display, sourceRect: rect) }
                return self.inputOverlay.compositeIfActive(over: base ?? img) ?? base
            }
        )
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
        if settings.recordSystemAudio { try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: sampleQueue) }
        streamOutput = output; self.stream = stream
        inputOverlay.onPresentationStarted = { [weak output] in output?.notifyOverlayPresentationStarted() }
        inputOverlay.start(settings: settings, recordingArea: recordedArea(display: display, region: rect))
        if wantsMic, let dev = AudioDevices.microphone(forID: settings.microphoneDeviceID) {
            try? setupMicrophone(device: dev, engine: engine, windNoiseRemoval: settings.recordNoiseCancellation)
        }
        try await stream.startCapture()
        guard self.stream === stream else { throw ScreenCaptureError.recordingFailed }
    }

    private func composite(_ webcamFrame: WebcamRecordingFrame, over overlayImage: CGImage, display: DisplayDescriptor, sourceRect: CGRect?) -> CGImage {
        let w = overlayImage.width, h = overlayImage.height
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let colorSpace = SharedGPUContext.preferredColorSpace(for: overlayImage)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: bitmapInfo) else { return overlayImage }
        ctx.interpolationQuality = .high
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(overlayImage, in: full)
        let source = sourceRect ?? CGRect(origin: .zero, size: display.frame.size)
        let scale = CGFloat(w) / source.width
        let f = webcamFrame.frame
        let topY = (display.frame.maxY - f.maxY - source.minY) * scale
        let drawRect = CGRect(x: (f.minX - display.frame.minX - source.minX) * scale, y: CGFloat(h) - topY - f.height * scale,
                              width: f.width * scale, height: f.height * scale).integral
        guard drawRect.intersects(full) else { return overlayImage }
        ctx.saveGState()
        let clipped = drawRect.intersection(full)
        ctx.addPath(CGPath(roundedRect: clipped, cornerWidth: webcamFrame.cornerRadius * scale, cornerHeight: webcamFrame.cornerRadius * scale, transform: nil))
        ctx.clip()
        let imgAspect = CGFloat(webcamFrame.image.width) / CGFloat(webcamFrame.image.height)
        var imgRect = drawRect
        if imgAspect > drawRect.width / drawRect.height {
            imgRect.size.width = drawRect.height * imgAspect; imgRect.origin.x = drawRect.midX - imgRect.width / 2
        } else {
            imgRect.size.height = drawRect.width / imgAspect; imgRect.origin.y = drawRect.midY - imgRect.height / 2
        }
        ctx.draw(webcamFrame.image, in: imgRect)
        ctx.restoreGState()
        return ctx.makeImage() ?? overlayImage
    }

    private func setupMicrophone(device: AVCaptureDevice, engine: RecordingEngine, windNoiseRemoval: Bool) throws {
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        if windNoiseRemoval { _ = AudioDevices.setWindNoiseRemoval(true, on: input) }
        if session.canAddInput(input) { session.addInput(input) }
        let out = AVCaptureAudioDataOutput(), mic = RecordingMicOutput(engine: engine, sourceClock: session.synchronizationClock)
        out.setSampleBufferDelegate(mic, queue: sampleQueue)
        if session.canAddOutput(out) { session.addOutput(out) }
        session.startRunning()
        captureSession = session; micOutput = mic
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stopped = ObjectIdentifier(stream)
        Task { @MainActor [weak self] in
            // Closing the recorded window can end the stream before the user presses Stop.
            guard let self, let current = self.stream, ObjectIdentifier(current) == stopped else { return }
            if self.isStartingRecording {
                // The stream ended while startCapture() was suspended.
                self.stream = nil
            } else {
                self.stop()
            }
        }
    }

    private func stop() {
        guard isRecording, !isStoppingRecording else { return }
        let wasPausedAtStop = isPaused
        isStoppingRecording = true; isFinalizingRecording = true
        try? recoverySession.setPhase(.finalizing)
        isPaused = false; engine?.setPaused(false); hideBorder()
        captureSession?.stopRunning(); captureSession = nil; micOutput = nil
        let (eng, str, out, disp, rect) = (engine, stream, streamOutput, fallbackDisplay, fallbackSourceRect)
        stream = nil; streamOutput = nil; fallbackDisplay = nil; fallbackSourceRect = nil

        Task { @MainActor in
            try? await str?.stopCapture()
            await out?.waitForPendingOverlayFrame()
            if !wasPausedAtStop {
                out?.appendFinalOverlayFrameIfNeeded(presentationTime: CMClockGetTime(CMClockGetHostTimeClock()))
                // Only capture a desktop fallback frame if zero video frames were written so far;
                // never append an unredacted post-stop desktop frame onto an existing recording.
                if let disp, let img = try? await self.captureFallbackFrame(display: disp, sourceRect: rect) {
                    let composed = self.inputOverlay.compositeIfActive(over: img) ?? img
                    eng?.appendVideoImageIfNeeded(RecordingImageFrame(image: composed, presentationTime: CMClockGetTime(CMClockGetHostTimeClock())))
                }
            }
            eng?.appendBlackVideoFrameIfNeeded(presentationTime: CMClockGetTime(CMClockGetHostTimeClock()))
            self.webcam.stop(); self.inputOverlay.stop()
            await eng?.waitForQueuedAppends()
            eng?.finish { url in
                Task { @MainActor in
                    self.engine = nil; self.isRecording = false; self.isPaused = false; self.isStoppingRecording = false
                    self.onStateChange?(false)
                    if let url {
                        try? self.recoverySession.setPhase(.finalized)
                        self.onWillShowSaveDialog?()
                        DispatchQueue.main.async { [weak self] in self?.presentResultPage(tempURL: url) }
                    } else {
                        self.isFinalizingRecording = false; self.presentError(ScreenCaptureError.recordingFailed)
                    }
                }
            }
        }
    }

    private func captureFallbackFrame(display: DisplayDescriptor, sourceRect: CGRect?) async throws -> CGImage {
        let frame = try await captureService.captureDisplay(display)
        guard let r = sourceRect else { return frame.image }
        let s = display.scaleFactor
        guard let cropped = frame.image.cropping(to: CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).integral)
        else { throw ScreenCaptureError.recordingFailed }
        return cropped
    }

    private func presentResultPage(tempURL: URL) {
        let result = RecordingResultController()
        recordingResult = result
        result.present(
            tempURL: tempURL, suggestedName: suggestedFilename(), outputProfile: movieProfile,
            onExport: { [weak self] editedURL in
                guard let self else { return }
                self.recordingResult = nil
                var retained: URL?
                if editedURL != tempURL {
                    do { try self.recoverySession.replaceTemporaryURL(editedURL); try? FileManager.default.removeItem(at: tempURL) }
                    catch { retained = tempURL }
                }
                self.savePanel(for: editedURL, retainedRecoveryURL: retained)
            },
            onCancel: { [weak self] in
                self?.recordingResult = nil; self?.isFinalizingRecording = false
                try? FileManager.default.removeItem(at: tempURL)
                try? self?.recoverySession.clearAfterSuccessfulDisposition()
            }
        )
    }

    private func savePanel(for tempURL: URL, retainedRecoveryURL: URL? = nil) {
        defer { isFinalizingRecording = false }
        while true {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggestedFilename()
            panel.allowedContentTypes = [movieProfile.saveContentType]
            panel.canCreateDirectories = true
            AppPresentation.activateAppIfInteractive()
            guard panel.runModal() == .OK, let dest = panel.url else {
                try? FileManager.default.removeItem(at: tempURL)
                if let retainedRecoveryURL { try? FileManager.default.removeItem(at: retainedRecoveryURL) }
                try? recoverySession.clearAfterSuccessfulDisposition()
                return
            }
            do {
                try SafeFileExport.placeFile(from: tempURL, to: dest, preserveSource: false)
                if let retainedRecoveryURL { try? FileManager.default.removeItem(at: retainedRecoveryURL) }
                try? recoverySession.clearAfterSuccessfulDisposition()
                return
            } catch {
                if SafeFileExport.presentRecordingSaveFailureAlert(error: error, temporaryURL: tempURL) != .chooseAnotherLocation {
                    return
                }
            }
        }
    }

    private func suggestedFilename() -> String {
        RecordingFileNaming.suggestedMovieFilename(date: Date(), profile: movieProfile)
    }

    func openForTrim() {
        guard clipEditor == nil, !isRecording, !isStartingRecording, !isFinalizingRecording else { return }
        let open = NSOpenPanel()
        open.title = AppLocalization.string("recording.trim.open_panel.title", defaultValue: "Trim Video")
        open.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        open.canChooseDirectories = false; open.allowsMultipleSelection = false
        AppPresentation.activateAppIfInteractive()
        guard open.runModal() == .OK, let url = open.url else { return }
        let editor = VideoClipEditorController()
        clipEditor = editor
        editor.present(
            tempURL: url, suggestedName: suggestedFilename(), mode: .advanced,
            onSave: { [weak self] editedURL in self?.clipEditor = nil; self?.saveTrimmedClip(editedURL: editedURL, originalURL: url) },
            onCancel: { [weak self] in self?.clipEditor = nil }
        )
    }

    enum TrimSaveAction: Equatable { case move, copy }
    static func trimSaveAction(editedURL: URL, originalURL: URL) -> TrimSaveAction { editedURL == originalURL ? .copy : .move }

    private func saveTrimmedClip(editedURL: URL, originalURL: URL) {
        let action = Self.trimSaveAction(editedURL: editedURL, originalURL: originalURL)
        while true {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggestedFilename()
            panel.allowedContentTypes = [movieProfile.saveContentType]
            panel.canCreateDirectories = true
            AppPresentation.activateAppIfInteractive()
            guard panel.runModal() == .OK, let dest = panel.url else {
                if action == .move { try? FileManager.default.removeItem(at: editedURL) }
                return
            }
            do {
                try SafeFileExport.placeFile(
                    from: editedURL,
                    to: dest,
                    preserveSource: action == .copy || dest.standardizedFileURL == originalURL.standardizedFileURL
                )
                return
            } catch {
                if SafeFileExport.presentRecordingSaveFailureAlert(error: error, temporaryURL: editedURL) != .chooseAnotherLocation {
                    if action == .move {
                        try? recoverySession.start(temporaryURL: editedURL)
                        try? recoverySession.setPhase(.finalized)
                    }
                    return
                }
            }
        }
    }

    private func selectRegion(on display: DisplayDescriptor, completion: @escaping (CGRect?) -> Void) {
        Task { @MainActor in
            do {
                let frame = try await captureService.captureDisplay(display)
                let w = SnipWindow(contentRect: frame.display.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.level = .screenSaver; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                w.backgroundColor = .clear; w.isOpaque = false; w.isReleasedWhenClosed = false
                let view = SnipSelectionView(frame: CGRect(origin: .zero, size: frame.display.frame.size), image: frame.image)
                var holder: NSWindow? = w, lease: CrosshairCursorLease?
                view.onComplete = { rect in lease?.invalidate(); lease = nil; holder?.orderOut(nil); holder = nil; completion(rect) }
                w.contentView = view; AppPresentation.presentWindow(w, activate: true, firstResponder: view)
                lease = CrosshairCursorLease(window: w, purpose: .recordingSelection); lease?.activate()
            } catch { completion(nil) }
        }
    }

    private func cleanup() {
        captureSession?.stopRunning(); captureSession = nil; micOutput = nil
        stream = nil; streamOutput = nil
        engine?.cancelAndDiscard(); engine = nil
        try? recoverySession.clearAfterSuccessfulDisposition()
        fallbackDisplay = nil; fallbackSourceRect = nil
        isFinalizingRecording = false; isStartingRecording = false; isStoppingRecording = false
        hideBorder(); webcam.stop(); inputOverlay.stop(); isRecording = false; isPaused = false
    }

    private func presentError(_ error: Error) { NSAlert(error: error).runModal() }
}
