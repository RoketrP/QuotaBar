import CryptoKit
import Foundation

func signingKey(at url: URL, createIfNeeded: Bool) throws -> Curve25519.Signing.PrivateKey {
    let files = FileManager.default
    if !files.fileExists(atPath: url.path), createIfNeeded {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let key = Curve25519.Signing.PrivateKey()
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: key.rawRepresentation)
        try handle.close()
    }
    let attributes = try files.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular,
          let mode = attributes[.posixPermissions] as? Int, mode & 0o077 == 0 else {
        throw CocoaError(.fileReadNoPermission)
    }
    return try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: url))
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    let keyURL = root.appendingPathComponent(".signing/update-ed25519")
    switch args.first {
    case "public-key" where args.count == 1:
        print(try signingKey(at: keyURL, createIfNeeded: true).publicKey.rawRepresentation.base64EncodedString())
    case "sign" where args.count == 2:
        let data = try Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe)
        print(try signingKey(at: keyURL, createIfNeeded: false).signature(for: data).base64EncodedString())
    default:
        FileHandle.standardError.write(Data("Usage: swift scripts/sign_update.swift public-key | sign <archive>\n".utf8))
        exit(64)
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
