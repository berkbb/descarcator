// SPDX-License-Identifier: GPL-3.0-only
import DiskArbitration
import Foundation

// MARK: - Her çıkarmadan önce (madde 73)

/// DiskArbitration'ın ayırma onayı: Finder'ın `willUnmount` bildirimi yalnızca Finder'ın çıkarmalarında gelir;
/// `diskutil eject`, `hdiutil detach` ve öteki araçlar da diski DiskArbitration'dan ayırır ve her ayırmadan önce kayıtlı
/// her oturuma onay sorulur. Geri çağırma kendi seri kuyruğunda çalışır (ana iş parçacığı beklemez): izlenen bir bağlama
/// noktası değilse hemen onaylanır; izleniyorsa karar verene sorulur (kararı sınırlı bir süre bekleyebilir). Karar nil
/// ise onay, metinse o gerekçeyle itiraz (`kDAReturnBusy`). Zorla ayırmada itiraz sayılmaz; bu yol yalnızca duraklatır.
public final class UnmountApproval: @unchecked Sendable {
    /// Bağlama noktası (çekirdeğin yazdığı biçimde) → true: onay; false: `reason` gerekçesiyle itiraz.
    public typealias Decider = @Sendable (String) -> Bool

    private let session: DASession
    private let queue = DispatchQueue(label: "com.babadogantech.descarcator.unmount-approval", qos: .userInitiated)
    private let decider: Decider
    private let lock = NSLock()
    private var watched: Set<String> = []
    private var reason = ""
    private var registered = false

    public init?(decider: @escaping Decider) {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return nil }
        self.session = session
        self.decider = decider
    }

    /// Onaydan önce karar verene sorulan bağlama noktaları (aktarımların disklerinin noktaları). Boşsa her ayırma hemen
    /// onaylanır.
    public func watch(_ mountPaths: Set<String>, reason: String) {
        let keys = Set(mountPaths.map(DiskVolumes.kernelPath))
        lock.withLock {
            watched = keys
            self.reason = reason
        }
    }

    public func isWatched(_ mountPath: String) -> Bool {
        let key = DiskVolumes.kernelPath(mountPath)
        return lock.withLock { watched.contains(key) }
    }

    public func start() {
        guard !lock.withLock({ registered }) else { return }
        lock.withLock { registered = true }
        DASessionSetDispatchQueue(session, queue)
        DARegisterDiskUnmountApprovalCallback(session, nil, Self.callback, Unmanaged.passUnretained(self).toOpaque())
    }

    public func stop() {
        guard lock.withLock({ registered }) else { return }
        lock.withLock { registered = false }
        DAUnregisterCallback(session, unsafeBitCast(Self.callback, to: UnsafeMutableRawPointer.self),
                             Unmanaged.passUnretained(self).toOpaque())
        DASessionSetDispatchQueue(session, nil)
    }

    deinit { stop() }

    /// Ayrılacak birimin bağlama noktası; birim bağlı değilse (bağlanmamış bir bölüm) nil.
    static func mountPath(of disk: DADisk) -> String? {
        guard let description = DADiskCopyDescription(disk) as? [String: Any],
              let url = description[kDADiskDescriptionVolumePathKey as String] as? URL else { return nil }
        return url.path
    }

    /// Geri çağırmanın kararı (sınamalar için ayrı).
    func decide(mountPath: String?) -> String? {
        guard let mountPath, isWatched(mountPath) else { return nil }
        return decider(DiskVolumes.kernelPath(mountPath)) ? nil : lock.withLock { reason }
    }

    private static let callback: DADiskUnmountApprovalCallback = { disk, context in
        guard let context else { return nil }
        let approval = Unmanaged<UnmountApproval>.fromOpaque(context).takeUnretainedValue()
        guard let reason = approval.decide(mountPath: UnmountApproval.mountPath(of: disk)) else { return nil }
        // DiskArbitration itirazı kullandıktan sonra bırakır.
        return Unmanaged.passRetained(DADissenterCreate(kCFAllocatorDefault, DAReturn(truncatingIfNeeded: kDAReturnBusy), reason as CFString))
    }
}
