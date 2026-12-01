import CommonCrypto
import Foundation
import Security
import Testing
@testable import QuotaAdapters

struct SafeStorageTests {
    private func fixture() throws -> (URL, Data) {
        let password = Data("test-password".utf8)
        let key = try #require(SafeStorageReader.derivePBKDF2Key(password: password))
        let plain = Data(#"{"token":"test-only-token"}"#.utf8)
        var encrypted = Data(count: plain.count + kCCBlockSizeAES128)
        let capacity = encrypted.count
        var written = 0
        let iv = [UInt8](repeating: 0x20, count: 16)
        let status = encrypted.withUnsafeMutableBytes { out in
            key.withUnsafeBytes { k in plain.withUnsafeBytes { input in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        k.baseAddress, key.count, iv, input.baseAddress, plain.count, out.baseAddress, capacity, &written)
            } }
        }
        #expect(status == kCCSuccess)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try (Data("v10".utf8) + encrypted.prefix(written)).write(to: url)
        return (url, password)
    }

    @Test func silentReadRecoversAfterPermissionChangesAndCachesOnlySuccessfulKey() throws {
        let (url, password) = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        var allowed = false
        var reads = 0
        let reader = SafeStorageReader { _, interactive in
            #expect(!interactive)
            reads += 1
            return allowed ? .password(password) : .needsAuthorization
        }
        #expect(reader.decryptFile(candidateFiles: [url], candidateServices: ["test"], interactive: false).state == "needs_authorization")
        allowed = true
        #expect(reader.decryptFile(candidateFiles: [url], candidateServices: ["test"], interactive: false).state == "available")
        #expect(reader.decryptFile(candidateFiles: [url], candidateServices: ["test"], interactive: false).state == "available")
        #expect(reads == 2)
    }

    @Test func cancellationStopsBeforePromptingForAnotherService() throws {
        let (url, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        var services: [String] = []
        let reader = SafeStorageReader { service, interactive in
            #expect(interactive)
            services.append(service)
            return .cancelled
        }
        let result = reader.decryptFile(candidateFiles: [url], candidateServices: ["first", "second"], interactive: true)
        #expect(result.state == "cancelled")
        #expect(services == ["first"])
    }

    @Test func corruptOldFileDoesNotHideValidNewLoginOrRepeatPrompts() throws {
        let (url, password) = try fixture()
        let corrupt = url.appendingPathExtension("old")
        try Data("v10invalid".utf8).write(to: corrupt)
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: corrupt) }
        var calls = 0
        let reader = SafeStorageReader { _, _ in calls += 1; return .password(password) }
        let result = reader.decryptFile(candidateFiles: [corrupt, url], candidateServices: ["fixture"], interactive: true)
        #expect(result.state == "available")
        #expect(result.matchedService == "fixture")
        #expect(calls == 1)
        #expect(reader.decryptFile(candidateFiles: [corrupt, url], candidateServices: ["fixture"], interactive: false).state == "available")
        #expect(calls == 1)
        let bad = SafeStorageReader { _, _ in .password(Data("wrong".utf8)) }
        #expect(bad.decryptFile(candidateFiles: [url], candidateServices: ["fixture"], interactive: false).state == "missing")
        #expect(SafeStorageReader.decryptV10(Data(), symmetricKey: password) == nil)
        #expect(SafeStorageReader.decryptV10(Data("v10".utf8), symmetricKey: password) == nil)
        #expect(SafeStorageReader.decryptV10(Data("v10bad".utf8), symmetricKey: password) == nil)
    }

    @Test func keychainErrorsAndSilentQueryFlagsAreMappedWithoutPrompts() {
        for interactive in [true, false] {
            for status in [errSecSuccess, errSecUserCanceled, errSecInteractionNotAllowed, errSecAuthFailed, errSecItemNotFound, errSecParam] {
                let result = SafeStorageReader.readKeychainPassword(service: "fixture", interactive: interactive, queryItem: { query, output in
                    let values = query as NSDictionary
                    #expect(values[kSecAttrService] as? String == "fixture")
                    #expect((values[kSecUseAuthenticationUI] != nil) == !interactive)
                    output.pointee = Data("fixture-password".utf8) as CFData
                    return status
                })
                switch result {
                case .password(let value): #expect(status == errSecSuccess); #expect(value == Data("fixture-password".utf8))
                case .cancelled: #expect(status == errSecUserCanceled)
                case .needsAuthorization: #expect(status == errSecInteractionNotAllowed || status == errSecAuthFailed)
                case .missing: #expect(status == errSecItemNotFound || status == errSecParam)
                }
            }
        }
        let missing = SafeStorageReader.readKeychainPassword(service: "fixture", interactive: false, queryItem: { _, output in output.pointee = Data() as CFData; return errSecSuccess })
        if case .missing = missing {} else { Issue.record("Empty key must be missing") }
    }
}
