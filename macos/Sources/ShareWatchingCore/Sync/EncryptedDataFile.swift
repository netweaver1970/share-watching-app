// SPDX-License-Identifier: Apache-2.0
// The synced data file: the app's data, compressed and encrypted with a key made from your
// passphrase, so the folder it syncs through (Google Drive, OneDrive, Proton Drive, iCloud,
// your own WebDAV server) only ever holds something it can't read. Like a KeePassXC database:
// one file, any place, the passphrase never leaves your devices.
//
// Quantum computers: the file uses no public-key cryptography (RSA, elliptic curves), which is
// what Shor's algorithm breaks. Only symmetric primitives with 256-bit keys: ChaCha20-Poly1305
// and PBKDF2-HMAC-SHA256. Grover's algorithm at best halves their strength, leaving 128 bits,
// the level NIST treats as safe against quantum attacks (its category 5 is AES-256). A stolen
// copy can't be "harvested now, decrypted later". The remaining weak point is a guessable
// passphrase, quantum or not: hence the slow key derivation and the length rule.
// The header names the algorithms, so a later format can change them and still read this one.
//
// Layout: "SWDATA1\n", one line of JSON header (format, key derivation and its salt, file id),
// then ChaChaPoly's sealed box (nonce + ciphertext + tag) of the LZFSE-compressed JSON. The
// header is authenticated with the data, so it can't be changed unnoticed.
import CommonCrypto
import CryptoKit
import Foundation

public enum DataFileError: Error, Equatable, LocalizedError {
    case notADataFile, unsupportedVersion(Int), wrongPassphrase, damaged

    public var errorDescription: String? {
        switch self {
        case .notADataFile: "This is not a Share Watching data file."
        case .unsupportedVersion(let v): "This data file was written by a newer version (format \(v)). Update the app."
        case .wrongPassphrase: "The passphrase is not right for this data file."
        case .damaged: "The data file is damaged."
        }
    }
}

public struct DataFileHeader: Codable, Hashable, Sendable {
    public var format = 1
    /// Stays the same for the life of the file: devices remember their key under it.
    public var fileID: UUID
    public var kdf = "PBKDF2-SHA256"
    public var cipher = EncryptedDataFile.cipherName
    public var iterations: Int
    public var salt: Data
    public init(fileID: UUID = UUID(), iterations: Int = EncryptedDataFile.defaultIterations, salt: Data = EncryptedDataFile.randomSalt()) {
        self.fileID = fileID
        self.iterations = iterations
        self.salt = salt
    }
}

public enum EncryptedDataFile {
    static let magic = Data("SWDATA1\n".utf8)
    /// OWASP's 2023 advice for PBKDF2-HMAC-SHA256; about half a second on a phone, once per device.
    public static let defaultIterations = 600_000
    public static let kdfName = "PBKDF2-SHA256"
    /// 256-bit key: 128 bits left against Grover's search.
    public static let cipherName = "ChaCha20-Poly1305-256"
    public static let keyBits = 256

    public static func randomSalt() -> Data {
        Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) })
    }

    /// The key from the passphrase (slow on purpose: remember it in the Keychain, not the passphrase).
    public static func key(passphrase: String, header: DataFileHeader) -> SymmetricKey {
        let pw = Array(passphrase.precomposedStringWithCanonicalMapping.utf8)
        var out = [UInt8](repeating: 0, count: keyBits / 8)
        let status = header.salt.withUnsafeBytes { salt in
            pw.withUnsafeBufferPointer { p in
                p.baseAddress!.withMemoryRebound(to: Int8.self, capacity: pw.count) { pp in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pp, pw.count,
                                         salt.bindMemory(to: UInt8.self).baseAddress, header.salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(header.iterations),
                                         &out, out.count)
                }
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 failed")
        return SymmetricKey(data: out)
    }

    /// The header alone (to know which key to use) without decrypting.
    public static func header(of file: Data) throws -> DataFileHeader {
        try split(file).header
    }

    public static func seal(_ plain: Data, header: DataFileHeader, key: SymmetricKey) throws -> Data {
        let headerLine = try JSONEncoder().encode(header)
        let packed = try (plain as NSData).compressed(using: .lzfse) as Data
        let box = try ChaChaPoly.seal(packed, using: key, authenticating: headerLine)
        return magic + headerLine + Data("\n".utf8) + box.combined
    }

    public static func open(_ file: Data, key: SymmetricKey) throws -> Data {
        let (header, headerLine, body) = try split(file)
        guard header.format == 1, header.kdf == kdfName, header.cipher == cipherName, header.iterations >= 100_000,
              header.salt.count >= 16 else { throw DataFileError.unsupportedVersion(header.format) }
        let box: ChaChaPoly.SealedBox
        do { box = try ChaChaPoly.SealedBox(combined: body) } catch { throw DataFileError.damaged }
        let packed: Data
        do { packed = try ChaChaPoly.open(box, using: key, authenticating: headerLine) } catch { throw DataFileError.wrongPassphrase }
        do { return try (packed as NSData).decompressed(using: .lzfse) as Data } catch { throw DataFileError.damaged }
    }

    static func split(_ file: Data) throws -> (header: DataFileHeader, line: Data, body: Data) {
        guard file.starts(with: magic) else { throw DataFileError.notADataFile }
        let rest = file.dropFirst(magic.count)
        guard let nl = rest.firstIndex(of: UInt8(ascii: "\n")) else { throw DataFileError.damaged }
        let line = Data(rest[rest.startIndex..<nl])
        guard let header = try? JSONDecoder().decode(DataFileHeader.self, from: line) else { throw DataFileError.damaged }
        return (header, line, Data(rest[(nl + 1)...]))
    }
}

/// Remembers each data file's key on this device (in the Keychain, by file id), so the
/// passphrase is asked once per device, as KeePassXC's quick unlock does.
public struct DataFileKeyStore: Sendable {
    let secrets: any SecretStore
    public init(secrets: any SecretStore = KeychainStore(service: "com.sharewatching.datafile")) { self.secrets = secrets }

    public func key(for fileID: UUID) -> SymmetricKey? {
        secrets.get(account: fileID.uuidString).flatMap { Data(base64Encoded: $0) }.map { SymmetricKey(data: $0) }
    }

    public func remember(_ key: SymmetricKey, for fileID: UUID) {
        secrets.set(key.withUnsafeBytes { Data($0) }.base64EncodedString(), account: fileID.uuidString)
    }

    public func forget(_ fileID: UUID) { secrets.set(nil, account: fileID.uuidString) }
}
