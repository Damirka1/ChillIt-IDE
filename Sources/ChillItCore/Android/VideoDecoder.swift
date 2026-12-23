import Foundation
#if canImport(VideoToolbox)
import CoreMedia
import VideoToolbox
#else
import CVideoDecoder
#endif

/// A picture in BGRA, `width * 4` bytes per row.
public struct VideoFrame: Sendable {
    public let width: Int
    public let height: Int
    public let bytes: [UInt8]
}

/// Cuts an H.264 byte stream into NAL units.
///
/// A unit ends where the next one starts, so the last picture before the screen goes still would
/// wait for the next change. The caller flushes when the stream pauses.
struct NALSplitter {
    private var buffer: [UInt8] = []
    /// Where the search for the next start code goes on.
    private var scanned = 0
    /// Bytes arrived that belong to a unit already flushed: the flush came too early.
    private(set) var lostSync = false

    var hasPending: Bool { buffer.count > 4 }

    /// Returns complete units without their start codes.
    mutating func append(_ data: Data) -> [[UInt8]] {
        if buffer.isEmpty, let first = data.first, first != 0 { lostSync = true }
        buffer.append(contentsOf: data)
        var units: [[UInt8]] = []
        while let next = startCode(from: max(scanned, 3)) {
            let unit = strip(buffer[..<next])
            if !unit.isEmpty { units.append(unit) }
            buffer.removeFirst(next)
            scanned = 0
        }
        scanned = max(0, buffer.count - 3)
        return units
    }

    mutating func flush() -> [UInt8]? {
        let unit = strip(buffer[...])
        buffer = []
        scanned = 0
        return unit.isEmpty ? nil : unit
    }

    /// Index of the next `00 00 01` at or after `from`, counting a zero before it as part of it.
    private func startCode(from: Int) -> Int? {
        guard buffer.count >= from + 3 else { return nil }
        return buffer.withUnsafeBufferPointer { bytes in
            var i = from
            while i + 2 < bytes.count {
                if bytes[i + 2] > 1 { i += 3; continue }
                if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 { return bytes[i - 1] == 0 ? i - 1 : i }
                i += 1
            }
            return nil
        }
    }

    private func strip(_ unit: ArraySlice<UInt8>) -> [UInt8] {
        guard let one = unit.prefix(4).firstIndex(of: 1), unit[..<one].allSatisfy({ $0 == 0 }) else { return [] }
        return Array(unit[(one + 1)...])
    }
}

/// Decodes H.264 with the system's decoder. Use from one thread.
final class H264Decoder {
    struct Failure: LocalizedError {
        var errorDescription: String? {
            #if os(Linux)
            L("Install FFmpeg (libavcodec) to see the device's screen.")
            #else
            L("This system cannot decode the device's video.")
            #endif
        }
    }

    private var parameters: [UInt8: [UInt8]] = [:]

    #if canImport(VideoToolbox)
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    init() throws {}

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    /// Takes one NAL unit; returns a picture when the unit completes one.
    func decode(_ unit: [UInt8]) throws -> VideoFrame? {
        guard let kind = unit.first.map({ $0 & 0x1F }) else { return nil }
        if kind == 7 || kind == 8 {
            if parameters[kind] != unit {
                parameters[kind] = unit
                try makeSession()
            }
            return nil
        }
        guard kind == 1 || kind == 5, let session, let format else { return nil }
        // VideoToolbox takes a length in front of each unit instead of a start code.
        let payload = withUnsafeBytes(of: UInt32(unit.count).bigEndian) { Array($0) } + unit
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: payload.count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: payload.count,
                                                 flags: 0, blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: payload, blockBuffer: block, offsetIntoDestination: 0,
                                            dataLength: payload.count) == noErr else { throw Failure() }
        var sample: CMSampleBuffer?
        var size = payload.count
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { throw Failure() }
        nonisolated(unsafe) var frame: VideoFrame?
        // Without the asynchronous flag the handler runs before the call returns.
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr, let image { frame = Self.copy(image) }
        }
        return frame
    }

    private func makeSession() throws {
        guard let sps = parameters[7], let pps = parameters[8] else { return }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        let status = sps.withUnsafeBufferPointer { sps in
            pps.withUnsafeBufferPointer { pps in
                let pointers = [sps.baseAddress!, pps.baseAddress!]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: 2, parameterSetPointers: pointers, parameterSetSizes: [sps.count, pps.count],
                    nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        // A new stream sends its sizes one after the other, and until both came they may not match.
        guard status == noErr, let format else { return }
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                           imageBufferAttributes: attributes, outputCallback: nil,
                                           decompressionSessionOut: &session) == noErr else { throw Failure() }
    }

    private static func copy(_ image: CVImageBuffer) -> VideoFrame? {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return nil }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        let stride = CVPixelBufferGetBytesPerRow(image), row = width * 4
        let bytes = [UInt8](unsafeUninitializedCapacity: row * height) { target, count in
            for y in 0..<height { memcpy(target.baseAddress! + y * row, base + y * stride, row) }
            count = row * height
        }
        return VideoFrame(width: width, height: height, bytes: bytes)
    }
    #else
    private let decoder: OpaquePointer

    init() throws {
        guard let decoder = chillit_h264_create() else { throw Failure() }
        self.decoder = decoder
    }

    #if os(Windows)
    private var hasSlices = false
    /// Pictures that did not come in time; after a few of them waiting only costs.
    private var misses = 0
    #endif

    deinit { chillit_h264_destroy(decoder) }

    /// Takes one NAL unit; returns a picture when the unit completes one.
    func decode(_ unit: [UInt8]) throws -> VideoFrame? {
        guard let kind = unit.first.map({ $0 & 0x1F }) else { return nil }
        if kind == 7 || kind == 8 {
            parameters[kind] = unit
            return nil
        }
        guard kind == 1 || kind == 5 else { return nil }
        let start: [UInt8] = [0, 0, 0, 1]
        var input: [UInt8] = []
        if kind == 5 { for key: UInt8 in [7, 8] { if let set = parameters[key] { input += start + set } } }
        input += start + unit
        var ready = chillit_h264_decode(decoder, input, input.count)
        #if os(Windows)
        // Windows decodes on threads of its own. Without waiting, the picture would come with the next
        // one, and the last before the screen goes still would not be seen at all. The first bit after
        // the header is 0 for a further slice of a picture; then most units complete none.
        if unit.count > 1, unit[1] & 0x80 == 0 { hasSlices = true }
        if ready == 0, !hasSlices, misses < 3 {
            let end = ContinuousClock.now + .milliseconds(100)
            while ready == 0, ContinuousClock.now < end {
                Thread.sleep(forTimeInterval: 0.001)
                ready = chillit_h264_poll(decoder)
            }
            misses = ready == 0 ? misses + 1 : 0
        }
        #endif
        guard ready >= 0 else { throw Failure() }
        guard ready == 1 else { return nil }
        let width = Int(chillit_h264_width(decoder)), height = Int(chillit_h264_height(decoder))
        let bytes = [UInt8](unsafeUninitializedCapacity: width * height * 4) { target, count in
            chillit_h264_copy(decoder, target.baseAddress)
            count = width * height * 4
        }
        return VideoFrame(width: width, height: height, bytes: bytes)
    }
    #endif
}
