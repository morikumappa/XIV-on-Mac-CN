//
//  Encryption.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 18.03.22.
//

import CommonCrypto
import Foundation

public class TOTP {
    internal init(secret: Data) {
        self.secret = secret
    }

    private let secret: Data
    private let period = TimeInterval(30)
    private let digits = 6

    public var token: String {
        var counter = UInt64(Date().timeIntervalSince1970 / period).bigEndian
        let counterData = withUnsafeBytes(of: &counter) { Array($0) }
        let key = Data(
            bytes: &counter, count: MemoryLayout.size(ofValue: counter))
        let (hashAlgorithm, hashLength) = (
            CCHmacAlgorithm(kCCHmacAlgSHA1), Int(CC_SHA1_DIGEST_LENGTH)
        )
        let hashPtr = UnsafeMutablePointer<Any>.allocate(
            capacity: Int(hashLength))
        defer {
            hashPtr.deallocate()
        }
        secret.withUnsafeBytes { secretBytes in
            // Generate the key from the counter value.
            counterData.withUnsafeBytes { counterBytes in
                CCHmac(
                    hashAlgorithm, secretBytes.baseAddress, secret.count,
                    counterBytes.baseAddress, key.count, hashPtr)
            }
        }
        let hash = Data(bytes: hashPtr, count: Int(hashLength))
        var truncatedHash = hash.withUnsafeBytes { ptr -> UInt32 in
            let offset = ptr[hash.count - 1] & 0x0F
            let truncatedHashPtr = ptr.baseAddress! + Int(offset)
            return truncatedHashPtr.bindMemory(to: UInt32.self, capacity: 1)
                .pointee
        }
        truncatedHash = UInt32(bigEndian: truncatedHash)
        truncatedHash = truncatedHash & 0x7FFF_FFFF
        truncatedHash = truncatedHash % UInt32(pow(10, Float(digits)))
        return String(format: "%0*u", digits, truncatedHash)
    }
}
