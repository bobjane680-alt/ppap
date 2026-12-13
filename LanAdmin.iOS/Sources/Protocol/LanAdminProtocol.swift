import Foundation
import CryptoKit
import Compression

enum MessageType: UInt8 {
    case hello = 0x01
    case authChallenge = 0x02
    case authResponse = 0x03
    case authResult = 0x04
    case heartbeat = 0x05
    case error = 0x06

    case screenStart = 0x20
    case screenStop = 0x21
    case screenFrame = 0x22
    case inputMouse = 0x23
    case inputKey = 0x24
    case inputTouch = 0x25
    case clipboardSync = 0x26
    case powerCommand = 0x27
    case imeState = 0x28

    case fileListReq = 0x30
    case fileListResp = 0x31
    case fileDownloadReq = 0x32
    case fileUploadStart = 0x33
    case fileDataChunk = 0x34
    case fileTransferAck = 0x35
    case fileOpReq = 0x36
    case fileOpResp = 0x37

    case terminalOpen = 0x40
    case terminalInput = 0x41
    case terminalOutput = 0x42
    case terminalClose = 0x43
    case chatMessage = 0x50
}

struct MonitorDescriptor: Codable, Identifiable, Equatable {
    let index: Int
    let name: String
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let isPrimary: Bool
    var id: Int { index }
}

struct ScreenFrameData {
    let width: Int
    let height: Int
    let format: UInt8
    let seq: Int
    let imageData: Data
}

enum CryptoHelper {
    private static let authLabel = Data("LANADMIN-AUTH-V1".utf8)
    private static let sessionKeyLabel = Data("LANADMIN-SESSION-KEY-V1".utf8)

    static func sha256(_ password: String) -> Data {
        let digest = SHA256.hash(data: Data(password.utf8))
        return Data(digest)
    }

    static func computeAuthProofHex(password: String, challenge: Data) -> String {
        let key = SymmetricKey(data: sha256(password))
        var mac = HMAC<SHA256>(key: key)
        mac.update(data: challenge)
        mac.update(data: authLabel)
        return mac.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func deriveSessionKey(password: String, challenge: Data) -> SymmetricKey {
        let key = SymmetricKey(data: sha256(password))
        var mac = HMAC<SHA256>(key: key)
        mac.update(data: challenge)
        mac.update(data: sessionKeyLabel)
        return SymmetricKey(data: Data(mac.finalize()))
    }

    static func encryptAesGcm(key: SymmetricKey, plaintext: Data, aad: Data) throws -> Data {
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
        var out = Data(capacity: 12 + sealed.ciphertext.count + 16)
        out.append(contentsOf: nonce)
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    static func decryptAesGcm(key: SymmetricKey, encryptedPayload: Data, aad: Data) throws -> Data {
        guard encryptedPayload.count >= 28 else {
            throw NSError(domain: "LanAdmin", code: -1, userInfo: [NSLocalizedDescriptionKey: "Encrypted payload too short"])
        }
        let nonceData = encryptedPayload.prefix(12)
        let tagData = encryptedPayload.suffix(16)
        let cipherData = encryptedPayload.dropFirst(12).dropLast(16)
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: cipherData, tag: tagData)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
}

enum FrameCodec {
    static let headerSize = 10
    static let protocolVersion: UInt8 = 0x01
    static let magic: [UInt8] = [0x4C, 0x41, 0x44, 0x4D] // "LADM"
    static let maxPayloadSize = 16 * 1024 * 1024

    static func serializeFrame(type: MessageType, payload: Data, sessionKey: SymmetricKey?) throws -> Data {
        var header = Data(count: headerSize)
        header[0] = magic[0]
        header[1] = magic[1]
        header[2] = magic[2]
        header[3] = magic[3]
        header[4] = protocolVersion
        header[5] = type.rawValue

        let wirePayload: Data
        if let key = sessionKey {
            let encLen = UInt32(payload.count + 28)
            writeUInt32BE(&header, offset: 6, value: encLen)
            wirePayload = try CryptoHelper.encryptAesGcm(key: key, plaintext: payload, aad: header)
        } else {
            writeUInt32BE(&header, offset: 6, value: UInt32(payload.count))
            wirePayload = payload
        }

        var packet = Data(capacity: headerSize + wirePayload.count)
        packet.append(header)
        packet.append(wirePayload)
        return packet
    }

    static func decodeScreenFrame(_ payload: Data) -> ScreenFrameData? {
        guard payload.count >= 13 else { return nil }
        let w = Int(readUInt32BE(payload, offset: 0))
        let h = Int(readUInt32BE(payload, offset: 4))
        let fmt = payload[payload.startIndex + 8]
        let seq = Int(readUInt32BE(payload, offset: 9))
        let img = payload.subdata(in: (payload.startIndex + 13)..<payload.endIndex)
        return ScreenFrameData(width: w, height: h, format: fmt, seq: seq, imageData: img)
    }

    static func writeUInt32BE(_ data: inout Data, offset: Int, value: UInt32) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        let s = data.startIndex + offset
        return (UInt32(data[s]) << 24) |
               (UInt32(data[s + 1]) << 16) |
               (UInt32(data[s + 2]) << 8) |
               UInt32(data[s + 3])
    }
}

enum ZlibHelper {
    /// Decompresses RFC 1950 Zlib data (from C# ZLibStream) using Apple's native Compression framework.
    static func decompress(_ data: Data, maxOutputSize: Int) -> Data? {
        guard data.count > 6 else { return nil }
        // Strip 2-byte zlib header (0x78 ...) and 4-byte Adler32 trailer for raw deflate COMPRESSION_ZLIB
        let rawDeflate = data.subdata(in: 2..<(data.count - 4))
        var dst = Data(count: maxOutputSize)
        let decodedSize = rawDeflate.withUnsafeBytes { srcPtr -> Int in
            guard let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return dst.withUnsafeMutableBytes { dstPtr -> Int in
                guard let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase, maxOutputSize,
                    srcBase, rawDeflate.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedSize > 0 else { return nil }
        dst.count = decodedSize
        return dst
    }
}
