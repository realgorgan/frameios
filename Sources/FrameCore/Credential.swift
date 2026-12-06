#if canImport(CommonCrypto)
import Foundation
import CommonCrypto

public enum Credential {
    public static func derive(password: String, salt: String, iterations: Int = 600_000) throws -> String {
        guard iterations == 600_000 else { throw FrameError.invalidResponse }
        return try stretch(password: password, salt: salt, iterations: iterations)
    }
    public static func derivePIN(_ pin: String, salt: String) throws -> String {
        try stretch(password: pin, salt: salt, iterations: 100_000)
    }
    private static func stretch(password: String, salt: String, iterations: Int) throws -> String {
        guard !password.isEmpty, password.utf8.count <= 1024,
              salt.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil else { throw FrameError.invalidResponse }
        let saltBytes: [UInt8] = stride(from: 0, to: salt.count, by: 2).map { n in
            let a = salt.index(salt.startIndex, offsetBy: n), b = salt.index(a, offsetBy: 2)
            return UInt8(salt[a..<b], radix: 16)!
        }
        let passwordBytes = Array(password.utf8)
        var output = [UInt8](repeating: 0, count: 32)
        let result = passwordBytes.withUnsafeBytes { pass in
            saltBytes.withUnsafeBufferPointer { salt in
                output.withUnsafeMutableBufferPointer { out in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pass.baseAddress!.assumingMemoryBound(to: Int8.self),
                        passwordBytes.count, salt.baseAddress!, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations), out.baseAddress!, out.count)
                }
            }
        }
        guard result == kCCSuccess else { throw FrameError.server("Unable to process your password.") }
        return output.map { String(format: "%02x", $0) }.joined()
    }
}
#endif
