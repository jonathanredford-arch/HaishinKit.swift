@preconcurrency import AVFoundation
import Foundation

/// An actor that provides a stream playback feature.
package final actor IncomingStream {
    public private(set) var isRunning = false
    /// The sound transform value control.
    public var soundTransfrom: SoundTransform? {
        get async {
            return await audioPlayerNode?.soundTransfrom
        }
    }
    private lazy var mediaLink = MediaLink()
    private lazy var audioCodec = AudioCodec()
    private lazy var videoCodec = VideoCodec()
    private weak var stream: (any _Stream)?
    private var audioPlayerNode: AudioPlayerNode?
    private var bufferTime: TimeInterval = 0

    /// Creates a new instance.
    package init(_ stream: some _Stream) {
        self.stream = stream
    }

    /// Sets the sound transform value control.
    public func setSoundTransform(_ soundTransfrom: SoundTransform) async {
        await audioPlayerNode?.setSoundTransfrom(soundTransfrom)
    }

    /// Appends a sample buffer for playback.
    public func append(_ buffer: CMSampleBuffer) {
        if firstAppendAt == 0 { firstAppendAt = ProcessInfo.processInfo.systemUptime }
        switch buffer.formatDescription?.mediaType {
        case .audio:
            audioCodec.append(buffer)
        case .video:
            videoCodec.append(buffer)
        default:
            // No format description, so the buffer matches neither case and
            // cannot be routed. This is normal at startup: an H.264 format
            // description needs SPS+PPS, which ride with the first keyframe,
            // so coded frames that arrive before it — common when the session
            // joins mid-GOP — legitimately have none and are dropped until
            // the keyframe lands. That can easily be dozens of frames at
            // 30fps, so a plain count is the wrong signal.
            //
            // The failure worth reporting is drops that DON'T stop: a track
            // being genuinely discarded (e.g. a mis-parsed PID) keeps
            // producing unroutable buffers indefinitely. So only warn once
            // the drops are still happening past a grace window from the
            // first buffer — by then any real keyframe has long arrived.
            droppedUnclassified += 1
            let elapsed = ProcessInfo.processInfo.systemUptime - firstAppendAt
            guard elapsed > Self.droppedGraceSeconds else { return }
            if !loggedUnclassifiedDrops || droppedUnclassified % 200 == 0 {
                loggedUnclassifiedDrops = true
                HKDiagnostics.log(
                    "Error",
                    "still dropping sample buffers with no usable format "
                    + "description \(String(format: "%.0f", elapsed))s in "
                    + "(\(droppedUnclassified) total) — a track is being discarded")
            }
        }
    }

    /// systemUptime of the first appended buffer, used to distinguish
    /// startup drops (which stop by the first keyframe) from a track that
    /// is genuinely undecodable (drops that never stop).
    private var firstAppendAt: Double = 0
    private var loggedUnclassifiedDrops = false
    /// How long unroutable buffers are tolerated before it's treated as a
    /// real problem rather than a mid-GOP startup join. Generous enough to
    /// cover a slow keyframe interval.
    private static let droppedGraceSeconds: Double = 5
    private var droppedUnclassified = 0

    /// Appends an audio buffer for playback.
    public func append(_ buffer: AVAudioBuffer, when: AVAudioTime) {
        audioCodec.append(buffer, when: when)
    }

    /// Starts playback with a configuration captured by the requesting stream.
    package func startRunning(bufferTime: TimeInterval) {
        guard !isRunning else { return }
        self.bufferTime = bufferTime
        startRunning()
    }

    /// Attaches an audio player.
    public func attachAudioPlayer(_ audioPlayer: AudioPlayer?) async {
        await audioPlayerNode?.detach()
        audioPlayerNode = await audioPlayer?.makePlayerNode()
        await audioPlayerNode?.setBufferTime(bufferTime)
        await mediaLink.setAudioPlayer(audioPlayerNode)
    }
}

extension IncomingStream: AsyncRunner {
    // MARK: AsyncRunner
    public func startRunning() {
        guard !isRunning else {
            return
        }
        audioCodec.settings.format = .pcm
        videoCodec.startRunning()
        audioCodec.startRunning()
        isRunning = true
        Task { [bufferTime] in
            await mediaLink.setBufferTime(bufferTime)
            await mediaLink.startRunning()
            for await video in await mediaLink.dequeue {
                await stream?.didReceive(video)
            }
        }
        Task {
            for await video in videoCodec.outputStream {
                await mediaLink.enqueue(video)
            }
        }
        Task { [bufferTime] in
            await audioPlayerNode?.setBufferTime(bufferTime)
            if audioPlayerNode == nil {
                // The player node is created by attachAudioPlayer. If the
                // runner starts first there is nothing to start, and every
                // decoded buffer below is sent to a nil optional — audio is
                // decoded and then thrown away in silence.
                HKDiagnostics.log(
                    "Error",
                    "audio runner started with no player node attached — "
                    + "attachAudioPlayer must be called before play()")
            }
            await audioPlayerNode?.startRunning()
            var decoded = 0
            for await audio in audioCodec.outputStream {
                decoded += 1
                if decoded == 1 {
                    HKDiagnostics.log(
                        "Audio",
                        "first decoded audio buffer from the codec"
                        + (audioPlayerNode == nil ? " — but no player node, discarding" : ""))
                }
                await audioPlayerNode?.enqueue(audio.0, when: audio.1)
                await stream?.didReceive(audio.0, when: audio.1)
            }
        }
    }

    public func stopRunning() {
        guard isRunning else {
            return
        }
        videoCodec.stopRunning()
        audioCodec.stopRunning()
        Task { await mediaLink.stopRunning() }
        Task { await audioPlayerNode?.stopRunning() }
        isRunning = false
    }
}
