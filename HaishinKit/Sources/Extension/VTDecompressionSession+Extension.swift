import Foundation
import VideoToolbox

/// Reports frames VideoToolbox accepts but then fails to decode. Those only
/// show up in the async callback, so they were a black picture with no error.
private final class DecodeFailureLog: @unchecked Sendable {
    static let shared = DecodeFailureLog()
    private let lock = NSLock()
    private var count = 0

    func note(_ status: OSStatus) {
        let count = lock.withLock {
            self.count += 1
            return self.count
        }
        if count == 1 || count % 100 == 0 {
            HKDiagnostics.log("Error", "Video frame failed to decode (\(count) total), VideoToolbox status \(status)")
        }
    }
}

extension VTDecompressionSession: VTSessionConvertible {
    static let defaultDecodeFlags: VTDecodeFrameFlags = [
        ._EnableAsynchronousDecompression,
        ._EnableTemporalProcessing
    ]

    @inline(__always)
    func convert(_ sampleBuffer: CMSampleBuffer, output: @escaping VideoCodecOutputHandler) throws {
        var flagsOut: VTDecodeInfoFlags = []
        var _: VTEncodeInfoFlags = []
        let status = VTDecompressionSessionDecodeFrame(
            self,
            sampleBuffer: sampleBuffer,
            flags: Self.defaultDecodeFlags,
            infoFlagsOut: &flagsOut,
            outputHandler: { status, _, imageBuffer, presentationTimeStamp, duration in
                guard let imageBuffer else {
                    if status != noErr { DecodeFailureLog.shared.note(status) }
                    return
                }
                var status = noErr
                var outputFormat: CMFormatDescription?
                status = CMVideoFormatDescriptionCreateForImageBuffer(
                    allocator: kCFAllocatorDefault,
                    imageBuffer: imageBuffer,
                    formatDescriptionOut: &outputFormat
                )
                guard let outputFormat, status == noErr else {
                    return
                }
                var timingInfo = CMSampleTimingInfo(
                    duration: duration,
                    presentationTimeStamp: presentationTimeStamp,
                    decodeTimeStamp: .invalid
                )
                var sampleBuffer: CMSampleBuffer?
                status = CMSampleBufferCreateForImageBuffer(
                    allocator: kCFAllocatorDefault,
                    imageBuffer: imageBuffer,
                    dataReady: true,
                    makeDataReadyCallback: nil,
                    refcon: nil,
                    formatDescription: outputFormat,
                    sampleTiming: &timingInfo,
                    sampleBufferOut: &sampleBuffer
                )
                if let sampleBuffer {
                    output(sampleBuffer)
                }
            }
        )
        if status != noErr {
            throw VTSessionError.failedToConvert(status: status)
        }
    }

    func completeFrames() -> OSStatus {
        let status = VTDecompressionSessionFinishDelayedFrames(self)
        return status == noErr ? VTDecompressionSessionWaitForAsynchronousFrames(self) : status
    }

    func invalidate() {
        VTDecompressionSessionInvalidate(self)
    }
}
