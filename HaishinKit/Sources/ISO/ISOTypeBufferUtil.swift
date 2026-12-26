import Foundation

package struct ISOTypeBufferUtil {
    package let data: Data

    package init(data: Data) {
        self.data = data
    }

    package init?(bytes: UnsafePointer<UInt8>, count: UInt32) {
        self.init(data: Data(bytes: bytes, count: Int(count)))
    }

    package init?(data: Data?) {
        guard let data = data else {
            return nil
        }
        self.init(data: data)
    }

    package func toByteStream() -> Data {
        let buffer = ByteArray(data: data)
        var result = Data()
        while 0 < buffer.bytesAvailable {
            do {
                let length: Int = try Int(buffer.readUInt32())
                result.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
                result.append(try buffer.readBytes(length))
            } catch {
                logger.error("\(buffer)")
            }
        }
        return result
    }

    /// Converts Annex B to NAL units with 4-byte length prefixes, whatever
    /// mix of 3- and 4-byte start codes the input uses.
    ///
    /// `toNALFileFormat` keeps each start code's size, so a 3-byte one
    /// becomes a 3-byte length. Format descriptions built from parameter sets
    /// declare 4-byte lengths, so VideoToolbox can't parse such a frame.
    static package func toLengthPrefixedNALUnits(_ data: Data) -> Data {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var result = Data(capacity: bytes.count + 64)
            var start: Int?
            func appendUnit(upTo end: Int) {
                guard let start, start < end else { return }
                withUnsafeBytes(of: UInt32(end - start).bigEndian) { result.append(contentsOf: $0) }
                result.append(contentsOf: bytes[start..<end])
            }
            var i = 2
            while i < bytes.count {
                guard bytes[i] == 1 && bytes[i - 1] == 0 && bytes[i - 2] == 0 else {
                    i += 1
                    continue
                }
                appendUnit(upTo: 3 <= i && bytes[i - 3] == 0 ? i - 3 : i - 2)
                start = i + 1
                i += 3
            }
            appendUnit(upTo: bytes.count)
            return result
        }
    }

    static package func toNALFileFormat(_ data: inout Data) {
        var lastIndexOf = data.count - 1
        for i in (2..<data.count).reversed() {
            guard data[i] == 1 && data[i - 1] == 0 && data[i - 2] == 0 else {
                continue
            }
            let startCodeLength = 0 <= i - 3 && data[i - 3] == 0 ? 4 : 3
            let start = 4 - startCodeLength
            let length = lastIndexOf - i
            if 0 < length {
                data.replaceSubrange(i - startCodeLength + 1...i, with: Int32(length).bigEndian.data[start...])
                lastIndexOf = i - startCodeLength
            }
        }
    }
}
