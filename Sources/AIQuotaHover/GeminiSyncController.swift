import ApplicationServices
import Foundation

/// One user-initiated sync continues across the asynchronous system permission prompt.
@MainActor
final class GeminiSyncController {
    enum State { case waitingForPermission, reading, waitingForUsagePage }

    private var requestedPermission = false
    private let isTrusted: () -> Bool
    private let requestPermission: () -> Void
    private let read: () async throws -> QuotaItem
    private let pause: () async throws -> Void
    private let permissionAttempts: Int
    private let readAttempts: Int

    init(
        isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
        requestPermission: @escaping () -> Void = {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        },
        read: @escaping () async throws -> QuotaItem = {
            try await Task.detached(priority: .userInitiated) { try GeminiDesktopQuota.read() }.value
        },
        pause: @escaping () async throws -> Void = { try await Task.sleep(nanoseconds: 1_000_000_000) },
        permissionAttempts: Int = 120,
        readAttempts: Int = 30
    ) {
        self.isTrusted = isTrusted
        self.requestPermission = requestPermission
        self.read = read
        self.pause = pause
        self.permissionAttempts = permissionAttempts
        self.readAttempts = readAttempts
    }

    func sync(onState: (State) -> Void) async throws -> QuotaItem {
        try Task.checkCancellation()
        if !isTrusted() {
            onState(.waitingForPermission)
            if !requestedPermission {
                requestedPermission = true
                requestPermission()
            }
            for _ in 0..<permissionAttempts {
                if isTrusted() { break }
                try await pause()
                try Task.checkCancellation()
            }
            guard isTrusted() else { throw GeminiDesktopQuota.ReadError.permissionRequired }
        }

        onState(.reading)
        var lastError: GeminiDesktopQuota.ReadError = .openLimits
        var askedForPage = false
        for attempt in 0..<readAttempts {
            try Task.checkCancellation()
            guard isTrusted() else { throw GeminiDesktopQuota.ReadError.permissionRequired }
            do {
                let item = try await read()
                try Task.checkCancellation()
                return item
            } catch let error as GeminiDesktopQuota.ReadError {
                if error == .permissionRequired { throw error }
                lastError = error
                if !askedForPage {
                    askedForPage = true
                    onState(.waitingForUsagePage)
                }
            }
            if attempt + 1 < readAttempts { try await pause() }
        }
        throw lastError
    }
}
