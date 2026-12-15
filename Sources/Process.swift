import Foundation
import Security

struct CommandOutput { let text: String; let status: Int32 }
enum Commands {
    static func run(_ executable: String, _ arguments: [String], cwd: URL? = nil,
                    environment: [String: String] = [:], input: Data? = nil, timeout: TimeInterval = 120) async throws -> CommandOutput {
        try await Task.detached(priority: .utility) {
            try runBlocking(executable, arguments, cwd: cwd, environment: environment, input: input, timeout: timeout)
        }.value
    }
    private static func runBlocking(_ executable: String, _ arguments: [String], cwd: URL?, environment: [String: String], input: Data?, timeout: TimeInterval) throws -> CommandOutput {
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
        process.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        environment.forEach { env[$0] = $1 }; process.environment = env
        let output = Pipe(), stdin = Pipe(); process.standardOutput = output; process.standardError = output; process.standardInput = stdin
        let collector = CommandCollector()
        output.fileHandleForReading.readabilityHandler = { handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil }
            else { collector.append(bytes) }
        }
        try process.run()
        if let input { try stdin.fileHandleForWriting.write(contentsOf: input) }; try? stdin.fileHandleForWriting.close()
        // The Mac can wake for maintenance with the command still in flight.
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while process.isRunning && clock.now < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
            process.waitUntilExit(); output.fileHandleForReading.readabilityHandler = nil
            throw MemoryError("Command timed out; no data was removed.")
        }
        output.fileHandleForReading.readabilityHandler = nil
        collector.append(output.fileHandleForReading.readDataToEndOfFile())
        return CommandOutput(text: String(decoding: collector.snapshot(), as: UTF8.self), status: process.terminationStatus)
    }
    static func shellQuote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func codexPath(override: String = "") throws -> String {
        let candidates = [override,
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        guard let path = candidates.first(where: { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw MemoryError("Codex CLI was not found. Set its executable path in Settings.")
        }
        return path
    }
}

protocol SecretVault: AnyObject {
    func value(account: String) throws -> String?
    func set(_ value: String?, account: String) throws
}
final class KeychainVault: SecretVault {
    let service: String
    init(service: String = "local.yasinjr.github") { self.service = service }
    func value(account: String) throws -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) else { throw MemoryError("Keychain access failed (\(status)). Unlock your login keychain and retry.") }
        return value
    }
    func set(_ value: String?, account: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw MemoryError("Keychain could not remove the credential (\(status)).") }; return
        }
        let update = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query; insert[kSecValueData as String] = Data(value.utf8)
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let result = SecItemAdd(insert as CFDictionary, nil)
            guard result == errSecSuccess else { throw MemoryError("Keychain could not save the credential (\(result)).") }; return
        }
        guard status == errSecSuccess else { throw MemoryError("Keychain could not update the credential (\(status)).") }
    }
}
struct CredentialAccess {
    static let appAccount = "_app_default_"
    let vault: any SecretVault
    func effective(project: String, aliases: [String] = []) throws -> String? {
        for account in [project] + aliases where account != Self.appAccount {
            if let value = try vault.value(account: account) { return value }
        }
        return try vault.value(account: Self.appAccount)
    }
    func mask(account: String) throws -> String? {
        guard let value = try vault.value(account: account) else { return nil }
        return "••••••••" + (value.count > 8 ? String(value.suffix(4)) : "")
    }
}
enum Keychain {
    static func save(_ secret: String, account: String) throws { try KeychainVault().set(secret.isEmpty ? nil : secret, account: account) }
    static func mask(account: String) throws -> String? { try CredentialAccess(vault: KeychainVault()).mask(account: account) }
    static func credentialHelper(account: String, allowedHost: String, aliases: [String] = []) {
        var fields: [String: String] = [:]
        while let line = readLine(), !line.isEmpty {
            let pair = line.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { fields[pair[0]] = pair[1] }
        }
        guard fields["protocol"] == "https", fields["host"]?.lowercased() == allowedHost.lowercased() else { return }
        do {
            guard let token = try CredentialAccess(vault: KeychainVault()).effective(project: account, aliases: aliases) else { return }
            print("username=x-access-token\npassword=\(token)\n")
        } catch { fputs("YasinJr could not access its GitHub credential. Check Settings.\n", stderr) }
    }
}

private final class CommandCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) { lock.lock(); defer { lock.unlock() }; if data.count < 4_000_000 { data.append(chunk.prefix(4_000_000 - data.count)) } }
    func snapshot() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}
