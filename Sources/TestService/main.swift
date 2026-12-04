import CryptoKit
import Foundation
import VaultCore

do {
    let request = try Wire.read(ServiceRequest.self, from: .standardInput)
    guard request.destination == DemoService.host, request.path == DemoService.path,
          DemoService.validVideoID(request.videoID), request.authorization.hasPrefix("Bearer ") else { exit(2) }
    let bytes = request.authorization.dropFirst("Bearer ".count).utf8
    guard !bytes.isEmpty, bytes.count <= 256, bytes.allSatisfy({ (33...126).contains($0) }) else { exit(2) }
    let digest = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    try Wire.write(ServiceReply(videoID: request.videoID, status: "已完成", receivedKeyDigest: digest), to: .standardOutput)
} catch {
    exit(3)
}
