import Foundation

/// SplitCam (16.12.2026): the chunks that wait for the network, in their order, and how the video frames among them are left out without
/// closing the connection.
///
/// A platform that gets slow has seconds of video waiting that was made for the whole bit rate: at 500 kbps it went on sending them for a
/// minute, six frames a second and the sound at a tenth of its pace (the stand, 16.12.2026). Only whole messages are left out, never the
/// rest of one that has begun; the sound, the formats and the commands stay. A frame's header holds the time since the frame before it, so
/// the first one sent after those left out gets their times added.
struct RTMPWaiting {
    struct Chunk: Sendable {
        let data: Data
        /// The number of the video frame it belongs to; nil: not a frame, never left out.
        fileprivate let frame: Int?
        fileprivate let isFirst: Bool
        /// The bytes of the same message after this chunk.
        fileprivate let rest: Int
    }

    /// Bytes that have not left yet.
    private(set) var bytes = 0
    /// Those of them that are video frames.
    private var frameBytes = 0
    private var lastFrame = 0
    /// The frames up to this one are left out.
    private var leftOut = 0
    private var begun = 0
    private var begunRest = 0
    /// Milliseconds of the frames left out since the last one sent.
    private var owed: UInt32 = 0

    mutating func put(_ chunks: [Data], isFrame: Bool) -> [Chunk] {
        var rest = chunks.reduce(0) { $0 + $1.count }
        bytes += rest
        if isFrame {
            frameBytes += rest
            lastFrame += 1
        }
        return chunks.enumerated().map { index, data in
            rest -= data.count
            return Chunk(data: data, frame: isFrame ? lastFrame : nil, isFirst: index == 0, rest: rest)
        }
    }

    /// The chunk's turn has come: its bytes, or nil when it is left out.
    mutating func take(_ chunk: Chunk) -> Data? {
        guard let frame = chunk.frame else { return chunk.data }
        if frame <= leftOut, frame != begun {
            if chunk.isFirst { owed += Self.time(chunk.data) }
            return nil
        }
        frameBytes -= chunk.data.count
        begun = frame
        begunRest = chunk.rest
        guard chunk.isFirst, owed > 0 else { return chunk.data }
        defer { owed = 0 }
        return Self.adding(owed, to: chunk.data)
    }

    mutating func left(_ count: Int) {
        bytes -= count
    }

    /// Every frame that waits now is left out, but for the rest of one that has begun. Returns their bytes.
    mutating func leaveOutFrames() -> Int {
        let gone = frameBytes - begunRest
        leftOut = lastFrame
        frameBytes = begunRest
        bytes -= gone
        return gone
    }

    // MARK: - The header of a frame: one byte (type 1 and the chunk stream), three of the time since the frame before

    private static func hasTime(_ data: Data) -> Bool { data.count >= 8 && data[data.startIndex] >> 6 == RTMPChunkType.one.rawValue && data[data.startIndex] & 0x3F > 1 }

    private static func time(_ data: Data) -> UInt32 {
        guard hasTime(data) else { return 0 }
        let at = data.startIndex
        return UInt32(data[at + 1]) << 16 | UInt32(data[at + 2]) << 8 | UInt32(data[at + 3])
    }

    private static func adding(_ more: UInt32, to data: Data) -> Data {
        guard hasTime(data) else { return data }
        var data = data
        let time = min(Self.time(data) + more, 0xFFFFFE), at = data.startIndex
        data[at + 1] = UInt8(time >> 16 & 0xFF)
        data[at + 2] = UInt8(time >> 8 & 0xFF)
        data[at + 3] = UInt8(time & 0xFF)
        return data
    }
}
