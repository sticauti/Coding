import CoreMedia
import Foundation
import ScreenCaptureKit
import VideoToolbox

func hostSeconds() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

/// Hardware H.264, one frame in, one frame out, no reordering. Output is Annex B for the browser's decoder.
final class Encoder {
    var onFrame: ((Data, Bool, Double) -> Void)?   // data, key frame, capture time (host seconds)
    private var session: VTCompressionSession?
    private let queue = DispatchQueue(label: "side.encode", qos: .userInteractive)
    private var wantKey = true
    private var last: CVPixelBuffer?
    private var repeats = 0
    private var timer: DispatchSourceTimer?
    private var lastPTS = 0.0

    init?(width: Int, height: Int) {
        let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
                                         encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                         outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr, let s = session else { return nil }
        let props: [(CFString, Any)] = [
            (kVTCompressionPropertyKey_RealTime, true),
            (kVTCompressionPropertyKey_AllowFrameReordering, false),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel),
            (kVTCompressionPropertyKey_ExpectedFrameRate, 60),
            (kVTCompressionPropertyKey_AverageBitRate, 25_000_000),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 1_000_000),   // key frames only when a viewer needs one
            (kVTCompressionPropertyKey_ColorPrimaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2),
            (kVTCompressionPropertyKey_TransferFunction, kCMFormatDescriptionTransferFunction_ITU_R_709_2),
            (kVTCompressionPropertyKey_YCbCrMatrix, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2),
        ]
        for (k, v) in props {
            let r = VTSessionSetProperty(s, key: k, value: v as CFTypeRef)
            if r != noErr { log("encoder: \(k) not accepted (\(r))") }
        }
        VTCompressionSessionPrepareToEncodeFrames(s)
        // A still screen sends no new frames. Send the last one a few more times so it arrives sharp, then go quiet.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.1, repeating: 0.1)
        t.setEventHandler { [weak self] in
            guard let self, let pb = self.last, self.repeats < 4 || self.wantKey, hostSeconds() - self.lastPTS > 0.09 else { return }
            self.repeats += 1
            self.run(pb, at: hostSeconds())
        }
        t.resume(); timer = t
    }

    func needKeyFrame() { queue.async { self.wantKey = true; self.repeats = 0 } }

    func encode(_ pb: CVPixelBuffer, at time: Double) {
        queue.async { self.last = pb; self.repeats = 0; self.run(pb, at: time) }
    }

    private func run(_ pb: CVPixelBuffer, at time: Double) {
        guard let s = session, time > lastPTS else { return }
        lastPTS = time
        let opts = wantKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        wantKey = false
        VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 1_000_000),
                                        duration: .invalid, frameProperties: opts, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard let self else { return }
            guard status == noErr, let sample, let (data, key) = annexB(sample) else { self.needKeyFrame(); return }
            self.onFrame?(data, key, time)
        }
    }

    func stop() {
        queue.sync {
            timer?.cancel(); timer = nil; last = nil
            if let s = session { VTCompressionSessionInvalidate(s) }
            session = nil
        }
    }
}

private func annexB(_ sample: CMSampleBuffer) -> (Data, Bool)? {
    guard let block = sample.dataBuffer, let format = sample.formatDescription else { return nil }
    let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
    let key = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
    let start = Data([0, 0, 0, 1])
    var out = Data()
    if key {
        for i in 0..<2 {   // SPS, PPS
            var p: UnsafePointer<UInt8>?; var n = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &n,
                                                                     parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
            out += start; out.append(p, count: n)
        }
    }
    guard let raw = try? block.dataBytes() else { return nil }
    var i = 0
    while i + 4 <= raw.count {
        let n = raw[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }
        guard n > 0, i + 4 + n <= raw.count else { return nil }
        out += start; out += raw[(i + 4)..<(i + 4 + n)]
        i += 4 + n
    }
    return (out, key)
}

/// Where pictures come from: one display, or a moving test picture (no permissions, no extra screen).
protocol Source: AnyObject { func stop() }

final class ScreenSource: NSObject, Source, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var stopped = false
    private let queue = DispatchQueue(label: "side.capture", qos: .userInteractive)
    private let onFrame: (CVPixelBuffer, Double) -> Void
    var onEnd: (() -> Void)?

    init(display id: CGDirectDisplayID, width: Int, height: Int, onFrame: @escaping (CVPixelBuffer, Double) -> Void) {
        self.onFrame = onFrame
        super.init()
        Task { @MainActor in
            for _ in 0..<30 where !stopped {   // a new screen takes a moment to show up in the list
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    if let d = content.displays.first(where: { $0.displayID == id }) { try await start(d, width, height); return }
                } catch { log("capture: \(error.localizedDescription)") }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if !stopped { log("capture: gave up on display \(id)"); onEnd?() }
        }
    }

    @MainActor private func start(_ d: SCDisplay, _ w: Int, _ h: Int) async throws {
        let c = SCStreamConfiguration()
        c.width = w; c.height = h
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.colorSpaceName = CGColorSpace.sRGB
        c.showsCursor = true
        c.queueDepth = 4
        let s = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        if stopped { try? await s.stopCapture() } else { stream = s; log("capture: \(w)x\(h) running") }
    }

    /// A capture keeps the screen's old position, so aim it again after screens move.
    func aim(_ id: CGDirectDisplayID) {
        Task { @MainActor in
            for _ in 0..<20 where !stopped {
                if let s = stream, let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                   let d = c.displays.first(where: { $0.displayID == id }), d.frame.origin == CGDisplayBounds(id).origin {
                    let f = SCContentFilter(display: d, excludingWindows: [])
                    do { try await s.updateContentFilter(f); log("capture \(id) aimed at \(f.contentRect), screen is at \(CGDisplayBounds(id))"); return }
                    catch { log("capture \(id): \(error.localizedDescription)") }
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if !stopped { log("capture \(id): could not be aimed") }
        }
    }

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete, let pb = sb.imageBuffer else { return }
        onFrame(pb, sb.presentationTimeStamp.seconds)
    }

    func stream(_ s: SCStream, didStopWithError error: Error) {
        log("capture stopped: \(error.localizedDescription)")
        DispatchQueue.main.async { if !self.stopped { self.onEnd?() } }
    }

    func stop() { stopped = true; stream?.stopCapture { _ in }; stream = nil }
}

final class TestSource: Source {
    private let timer: DispatchSourceTimer
    init(width: Int, height: Int, frames: Int, onFrame: @escaping (CVPixelBuffer, Double) -> Void) {
        var n = 0
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "side.test"))
        timer.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(1))
        timer.setEventHandler { [timer] in
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pb)
            guard let pb else { return }
            CVPixelBufferLockBaseAddress(pb, [])
            let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!, yr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            memset(y, 60, yr * height)
            // The frame number as 16 big black or white squares, so the viewer's picture can be checked pixel by pixel.
            for bit in 0..<16 where n >> bit & 1 == 1 {
                for row in 40..<80 { memset(y + row * yr + 40 + bit * 60, 220, 40) }
            }
            for row in 0..<200 { memset(y + (300 + row) * yr + (n * 8) % (width - 200), 200, 200) }
            memset(CVPixelBufferGetBaseAddressOfPlane(pb, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * height / 2)
            CVPixelBufferUnlockBaseAddress(pb, [])
            onFrame(pb, hostSeconds())
            n += 1
            if n == frames { timer.cancel() }   // then the picture stays still
        }
        timer.resume()
    }
    func stop() { timer.cancel() }
}
