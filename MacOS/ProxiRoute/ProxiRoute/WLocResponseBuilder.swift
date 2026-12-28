import Foundation

struct WLocLockedLocation: Equatable {
    let latitude: Double
    let longitude: Double
    let altitude: Double
    let horizontalAccuracy: Int64
    let verticalAccuracy: Int64
}

enum WLocBuildError: Error, Equatable {
    case emptyBody
    case arpcTruncated
    case arpcInvalidLength
    case arpcInvalidString
    case protobufInvalid
    case noWifiDevices
    case responseTooLarge
}

// The ARPC envelope of the Apple WLOC request.
//
// uint16 version, three Pascal strings (locale, app identifier, OS version),
// uint32 function id, uint32 payload length and the protobuf payload.
enum WLocARPC {
    static func payload(from data: Data) throws -> Data {
        var reader = WLocByteReader(data: data)
        _ = try reader.readUInt16()
        _ = try reader.readPascalString()
        _ = try reader.readPascalString()
        _ = try reader.readPascalString()
        _ = try reader.readUInt32()
        let length = Int(try reader.readUInt32())
        guard length <= reader.remaining else {
            throw WLocBuildError.arpcInvalidLength
        }
        return try reader.readData(count: length)
    }
}

private struct WLocByteReader {
    let data: Data
    var offset = 0

    var remaining: Int {
        data.count - offset
    }

    mutating func readUInt16() throws -> UInt16 {
        let bytes = try readBytes(count: 2)
        return (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
    }

    mutating func readUInt32() throws -> UInt32 {
        let bytes = try readBytes(count: 4)
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    mutating func readPascalString() throws -> String {
        let length = Int(try readUInt16())
        let bytes = try readData(count: length)
        guard let value = String(data: bytes, encoding: .utf8) else {
            throw WLocBuildError.arpcInvalidString
        }
        return value
    }

    mutating func readData(count: Int) throws -> Data {
        guard count >= 0, count <= remaining else {
            throw WLocBuildError.arpcTruncated
        }
        let range = offset..<(offset + count)
        offset += count
        return data.subdata(in: range)
    }

    private mutating func readBytes(count: Int) throws -> [UInt8] {
        Array(try readData(count: count))
    }
}

// Builds the WLOC response from the request, without SwiftProtobuf.
//
// The request protobuf is walked as wire fields. Every WifiDevice (field 2)
// keeps its BSSID and unknown fields, gets a fresh Location (field 2) with the
// configured coordinate, and the result is wrapped in the response envelope.
enum WLocResponseBuilder {

    private static let responsePrefix: [UInt8] = [0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00]

    static func buildResponseBody(fromRequestBody raw: Data,
                                  location: WLocLockedLocation) throws -> Data {
        guard !raw.isEmpty else { throw WLocBuildError.emptyBody }
        let payload = try WLocARPC.payload(from: raw)
        guard !payload.isEmpty else { throw WLocBuildError.protobufInvalid }
        let fields = try WLocProtobuf.fields(in: payload)
        var output = Data()
        var wifiCount = 0
        for field in fields {
            if field.number == 2, field.wireType == 2 {
                let device = try rewriteWifiDevice(field.value, location: location)
                appendLengthField(2, value: device, to: &output)
                wifiCount += 1
            } else if field.number == 3 || field.number == 4 || field.number == 33 {
                continue
            } else {
                output.append(field.raw)
            }
        }
        guard wifiCount > 0 else { throw WLocBuildError.noWifiDevices }
        guard output.count <= Int(UInt16.max) else { throw WLocBuildError.responseTooLarge }
        var response = Data(responsePrefix)
        response.append(UInt8((output.count >> 8) & 0xff))
        response.append(UInt8(output.count & 0xff))
        response.append(output)
        return response
    }

    private static func rewriteWifiDevice(_ data: Data,
                                          location: WLocLockedLocation) throws -> Data {
        let fields = try WLocProtobuf.fields(in: data)
        var output = Data()
        for field in fields where field.number != 2 {
            output.append(field.raw)
        }
        appendLengthField(2, value: locationBytes(location), to: &output)
        return output
    }

    private static func locationBytes(_ location: WLocLockedLocation) -> Data {
        var output = Data()
        appendVarintField(1, value: coordinate(location.latitude), to: &output)
        appendVarintField(2, value: coordinate(location.longitude), to: &output)
        appendVarintField(3, value: location.horizontalAccuracy, to: &output)
        appendVarintField(4, value: 3, to: &output)
        appendVarintField(5, value: Int64(location.altitude.rounded()), to: &output)
        appendVarintField(6, value: location.verticalAccuracy, to: &output)
        appendVarintField(11, value: 63, to: &output)
        appendVarintField(12, value: 467, to: &output)
        return output
    }

    private static func coordinate(_ value: Double) -> Int64 {
        return Int64((value * 100_000_000).rounded())
    }

    private static func appendVarintField(_ number: Int, value: Int64, to data: inout Data) {
        appendVarint(UInt64((number << 3) | 0), to: &data)
        appendVarint(UInt64(bitPattern: value), to: &data)
    }

    private static func appendLengthField(_ number: Int, value: Data, to data: inout Data) {
        appendVarint(UInt64((number << 3) | 2), to: &data)
        appendVarint(UInt64(value.count), to: &data)
        data.append(value)
    }

    private static func appendVarint(_ value: UInt64, to data: inout Data) {
        var remaining = value
        repeat {
            var byte = UInt8(remaining & 0x7f)
            remaining >>= 7
            if remaining != 0 { byte |= 0x80 }
            data.append(byte)
        } while remaining != 0
    }
}

private struct WLocProtoField {
    let number: Int
    let wireType: Int
    let raw: Data
    let value: Data
}

private enum WLocProtobuf {

    static func fields(in data: Data) throws -> [WLocProtoField] {
        var fields: [WLocProtoField] = []
        var offset = 0
        while offset < data.count {
            let start = offset
            let tag = try readVarint(data, offset: &offset)
            let number = Int(tag >> 3)
            let wireType = Int(tag & 0x07)
            guard number > 0 else { throw WLocBuildError.protobufInvalid }
            var value = Data()
            switch wireType {
            case 0:
                _ = try readVarint(data, offset: &offset)
            case 1:
                guard data.count - offset >= 8 else { throw WLocBuildError.protobufInvalid }
                offset += 8
            case 2:
                let length = try readVarint(data, offset: &offset)
                guard length <= UInt64(data.count - offset) else {
                    throw WLocBuildError.protobufInvalid
                }
                let count = Int(length)
                value = data.subdata(in: offset..<(offset + count))
                offset += count
            case 5:
                guard data.count - offset >= 4 else { throw WLocBuildError.protobufInvalid }
                offset += 4
            default:
                throw WLocBuildError.protobufInvalid
            }
            fields.append(WLocProtoField(number: number,
                                         wireType: wireType,
                                         raw: data.subdata(in: start..<offset),
                                         value: value))
        }
        return fields
    }

    private static func readVarint(_ data: Data, offset: inout Int) throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard offset < data.count, shift < 64 else {
                throw WLocBuildError.protobufInvalid
            }
            let byte = data[offset]
            offset += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
    }
}
