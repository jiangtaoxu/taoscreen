import Foundation
import Security

enum DesktopRuntime {
    static let defaults = UserDefaults.standard
    private static let bundleIdentifier: String = {
        if Bundle.main.bundleURL.pathExtension == "app", let identifier = Bundle.main.bundleIdentifier {
            return identifier
        }
        return "org.taoscreen.development"
    }()
    static let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(bundleIdentifier, isDirectory: true)
    static func keychainService(_ suffix: String) -> String { "\(bundleIdentifier).\(suffix)" }
}

enum DesktopFileKeychain {
    private static let lock = NSLock()

    static func perform(interactive: Bool, _ operation: () -> OSStatus) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        if interactive { return operation() }

        // 文件型钥匙串的 ACL 对话框独立于 LAContext。该设置作用于进程，因此串行执行并立即恢复。
        var wasAllowed: DarwinBoolean = false
        let queryStatus = SecKeychainGetUserInteractionAllowed(&wasAllowed)
        guard queryStatus == errSecSuccess else { return queryStatus }
        if !wasAllowed.boolValue { return operation() }
        let disableStatus = SecKeychainSetUserInteractionAllowed(false)
        guard disableStatus == errSecSuccess else { return disableStatus }
        let status = operation()
        let restoreStatus = SecKeychainSetUserInteractionAllowed(true)
        return restoreStatus == errSecSuccess ? status : restoreStatus
    }
}
