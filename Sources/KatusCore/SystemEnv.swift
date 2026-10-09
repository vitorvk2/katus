import Foundation
import Security

/// Environment variables and secrets the engine hands to its children.
public enum SystemEnv {
    /// Login shell PATH: launchd starts the engine with a minimal PATH,
    /// and the agents need to find git, gh, node, go and friends.
    public static let loginPath: String = {
        let fallback = [
            Paths.expand("~/.local/bin"), "/opt/homebrew/bin", "/opt/homebrew/sbin",
            "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ].joined(separator: ":")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-c", "printf %s \"$PATH\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return fallback }
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return fallback }
        let path = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return path.isEmpty ? fallback : path
    }()

    /// Environment for child processes (the agent CLIs).
    public static func forChildren() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = loginPath
        // Keeps a nested claude from thinking it runs inside another Claude Code session.
        env.removeValue(forKey: "CLAUDECODE")
        env.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
        return env
    }

    public static func omlxKey(_ config: Config) -> String? {
        if let key = config.omlx.key, !key.isEmpty { return key }
        let file = Paths.home.appending(path: ".omlx/settings.json")
        guard let data = try? Data(contentsOf: file), let json = JSONValue.parse(data) else { return nil }
        return json["auth"]?["api_key"]?.string
    }

    /// `OPENROUTER_API_KEY`, or the `katus`/`openrouter` Keychain item.
    public static func openRouterKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"], !env.isEmpty { return env }
        return keychain(service: "katus", account: "openrouter")
    }

    public static func keychain(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
