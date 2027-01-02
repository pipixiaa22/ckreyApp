#!/usr/bin/env swift
// Run only on the release Mac. Only the public key is checked into the app.
import CryptoKit
import Foundation
import Security

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "local.mangastudio.release-signing",
    kSecAttrAccount as String: "ed25519-v1"
]
var result: CFTypeRef?
let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &result)
let key: Curve25519.Signing.PrivateKey
let setup = CommandLine.arguments.dropFirst() == ["--init"]
if status == errSecItemNotFound, setup {
    key = Curve25519.Signing.PrivateKey()
    let item = query.merging([kSecValueData as String: key.rawRepresentation]) { $1 }
    let added = SecItemAdd(item as CFDictionary, nil)
    guard added == errSecSuccess else { fail("无法保存更新签名密钥（\(added)）。") }
} else {
    guard status == errSecSuccess, let raw = result as? Data else {
        fail("无法从钥匙串读取更新签名密钥（\(status)）。请使用原发布密钥。")
    }
    key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
}
let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
if setup { print(publicKey); exit(0) }
guard CommandLine.arguments.count == 1 else { fail("用法：Scripts/sign-update.swift") }
let verifier = try String(contentsOfFile: "Studio/App/Updates/UpdateInstaller.swift", encoding: .utf8)
guard verifier.contains("static let publicKey = \"\(publicKey)\"") else { fail("发布密钥与客户端不匹配。") }
let app = URL(fileURLWithPath: "dist/漫格.app")
guard let info = Bundle(url: app)?.infoDictionary,
      let version = info["CFBundleShortVersionString"] as? String,
      let build = info["CFBundleVersion"] as? String else { fail("请先打包正式版。") }
let bytes = try Data(contentsOf: URL(fileURLWithPath: "dist/漫格.dmg"), options: .mappedIfSafe)
let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
let binary = try Data(contentsOf: app.appendingPathComponent("Contents/MacOS/漫格"), options: .mappedIfSafe)
let binaryHash = SHA256.hash(data: binary).map { String(format: "%02x", $0) }.joined()
let payload = try JSONSerialization.data(withJSONObject: [
    "version": version, "build": build, "file": "MangaStudio-\(version).dmg",
    "size": bytes.count, "sha256": hash, "executableSHA256": binaryHash
] as [String: Any], options: [.sortedKeys])
let signed = try JSONSerialization.data(withJSONObject: [
    "payload": payload.base64EncodedString(),
    "signature": try key.signature(for: payload).base64EncodedString()
], options: [.sortedKeys])
let file = URL(fileURLWithPath: ".build/MangaStudio-update.json")
try signed.write(to: file, options: .atomic)
print(file.path, version, build, hash)
