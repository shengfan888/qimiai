import Foundation
import Darwin

/// A bounded, native-only projection. Never return a configuration document to JS.
enum LocalCLIConfiguration {
    struct Claude {
        var model = LocalCLICapabilities.Setting(source: "cli-default-unresolved")
        var effort = LocalCLICapabilities.Setting(source: "cli-default-unresolved")
        var aliases: [String: String] = [:]
        var extraModels: [LocalCLICapabilities.Model] = []
        var incomplete = false
    }
    struct Codex {
        var model = LocalCLICapabilities.Setting(source: "cli-default-unresolved")
        var effort = LocalCLICapabilities.Setting(source: "cli-default-unresolved")
        var incomplete = false
    }
    static let fileLimit = 1_048_576

    static func text(_ value: String?, limit: Int = 200) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= limit,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }
    static func effort(_ value: String?) -> String? {
        guard let value, value.range(of: "^[a-z][a-z0-9_-]{0,39}$", options: .regularExpression) != nil else { return nil }
        return value
    }
    static func data(at url: URL, limit: Int = fileLimit) throws -> Data? {
        // Follow user-managed configuration symlinks, then inspect the opened
        // descriptor. Nonblocking open also prevents a replaced path/FIFO from
        // hanging metadata inspection between a path check and the read.
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw WorkbenchError.io("read CLI configuration", errno)
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0,
              attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              attributes.st_size >= 0, attributes.st_size <= limit else { throw WorkbenchError.invalid("CLI configuration limit") }
        let bytes = try file.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else { throw WorkbenchError.invalid("CLI configuration limit") }
        return bytes
    }
    static func configurationRoot(_ variable: String, fallback: String, home: URL, environment: [String: String]) -> URL {
        guard let path = environment[variable], path.hasPrefix("/"), !path.contains("\0") else { return home.appendingPathComponent(fallback) }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func claude(directory: URL?, home: URL = FileManager.default.homeDirectoryForCurrentUser, environment: [String: String] = LocalCLIOptions.launchEnvironment()) -> Claude {
        var result = Claude()
        let root = configurationRoot("CLAUDE_CONFIG_DIR", fallback: ".claude", home: home, environment: environment)
        var locations: [(URL, String)] = [(root.appendingPathComponent("settings.json"), "claude-user-settings")]
        if let directory {
            locations += [(directory.appendingPathComponent(".claude/settings.json"), "claude-project-settings"),
                          (directory.appendingPathComponent(".claude/settings.local.json"), "claude-local-settings")]
        }
        var layers: [([String: JSONValue], String)] = []
        var env = environment.filter { LocalCLIOptions.claudeModelEnvironmentKeys.contains($0.key) }
        var envSources = Dictionary(uniqueKeysWithValues: env.keys.map { ($0, "claude-environment") })
        for (url, source) in locations {
            do {
                guard let bytes = try data(at: url) else { continue }
                guard let values = try JSONDecoder().decode(JSONValue.self, from: bytes).object else { result.incomplete = true; continue }
                layers.append((values, source))
                if let model = text(values["model"]?.string) { result.model = .init(value: model, source: source) }
                for key in LocalCLIOptions.claudeModelEnvironmentKeys {
                    if let value = values["env"]?.object?[key]?.string {
                        // Settings env overrides the CLI's inherited shell environment.
                        env[key] = value; envSources[key] = source
                    }
                }
                // Claude deliberately ignores modelPicker in project/local files.
                if source == "claude-user-settings" {
                    for row in (values["modelPicker"]?.object?["options"]?.array ?? []).prefix(100) {
                        guard let id = text(row.object?["model"]?.string) else { continue }
                        result.extraModels.append(.init(id: id, name: text(row.object?["label"]?.string, limit: 512) ?? id, efforts: nil))
                    }
                }
            } catch { result.incomplete = true }
        }
        if let model = text(env["ANTHROPIC_MODEL"]) {
            result.model = .init(value: model, source: envSources["ANTHROPIC_MODEL"] ?? "claude-environment")
        } else if result.model.value == nil, let model = text(env["ANTHROPIC_DEFAULT_MODEL"]) {
            result.model = .init(value: model, source: envSources["ANTHROPIC_DEFAULT_MODEL"] ?? "claude-environment")
        }
        for alias in ["opus", "sonnet", "haiku"] {
            if let mapped = text(env["ANTHROPIC_DEFAULT_\(alias.uppercased())_MODEL"]) { result.aliases[alias] = mapped }
        }
        let selected = result.model.value.flatMap { result.aliases[$0] ?? $0 }
        for (values, source) in layers {
            let perModel = selected.flatMap { values["modelSettings"]?.object?[$0]?.object?["effortLevel"]?.string }
            if let level = effort(perModel ?? values["effortLevel"]?.string) { result.effort = .init(value: level, source: source) }
        }
        if let level = effort(env["CLAUDE_CODE_EFFORT_LEVEL"]) {
            result.effort = .init(value: level, source: envSources["CLAUDE_CODE_EFFORT_LEVEL"] ?? "claude-environment")
        }
        if let id = text(env["ANTHROPIC_CUSTOM_MODEL_OPTION"]) {
            result.extraModels.append(.init(id: id, name: text(env["ANTHROPIC_CUSTOM_MODEL_OPTION_NAME"], limit: 512) ?? id, efforts: nil))
        }
        return result
    }

    /// Conservative fallback only. The CLI's config/read is authoritative for
    /// project trust, managed settings and TOML forms outside these scalar keys.
    static func codex(home: URL = FileManager.default.homeDirectoryForCurrentUser, environment: [String: String] = LocalCLIOptions.launchEnvironment()) -> Codex {
        var result = Codex()
        let root = configurationRoot("CODEX_HOME", fallback: ".codex", home: home, environment: environment)
        do {
            guard let bytes = try data(at: root.appendingPathComponent("config.toml")), let contents = String(data: bytes, encoding: .utf8) else { return result }
            let tables = try scalarTOML(contents)
            let base = tables[""] ?? [:]
            var selected = base
            var source = "codex-user-config"
            if let profile = base["profile"], let values = tables["profiles." + profile] {
                selected.merge(values) { _, new in new }; source = "codex-profile-config"
            }
            if let model = text(selected["model"]) { result.model = .init(value: model, source: source) }
            if let level = effort(selected["model_reasoning_effort"]) { result.effort = .init(value: level, source: source) }
        } catch { result.incomplete = true }
        return result
    }

    static func pi(directory: URL?, home: URL = FileManager.default.homeDirectoryForCurrentUser, environment: [String: String] = LocalCLIOptions.launchEnvironment()) -> Codex {
        var result = Codex()
        let root = configurationRoot("PI_CODING_AGENT_DIR", fallback: ".pi/agent", home: home, environment: environment)
        var locations = [(root.appendingPathComponent("settings.json"), "pi-user-settings")]
        if let directory { locations.append((directory.appendingPathComponent(".pi/settings.json"), "pi-project-settings")) }
        var provider: String?, model: String?
        for (url, source) in locations {
            do {
                guard let bytes = try data(at: url), let values = try JSONDecoder().decode(JSONValue.self, from: bytes).object else { continue }
                let changedProvider = text(values["defaultProvider"]?.string)
                let changedModel = text(values["defaultModel"]?.string)
                if let changedProvider { provider = changedProvider }
                if let changedModel { model = changedModel }
                if changedProvider != nil || changedModel != nil, let model, let id = text(provider.map { $0 + "/" + model } ?? model) { result.model = .init(value: id, source: source) }
                if let value = effort(values["defaultThinkingLevel"]?.string) { result.effort = .init(value: value, source: source) }
                if let id = result.model.value, let value = effort(values["modelThinkingLevels"]?.object?[id]?.string) { result.effort = .init(value: value, source: source) }
            } catch { result.incomplete = true }
        }
        return result
    }

    static func antigravity(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Codex {
        var result = Codex()
        do {
            guard let bytes = try data(at: home.appendingPathComponent(".gemini/antigravity-cli/settings.json")),
                  let values = try JSONDecoder().decode(JSONValue.self, from: bytes).object else { return result }
            if let model = text(values["model"]?.string) { result.model = .init(value: model, source: "antigravity-user-settings") }
        } catch { result.incomplete = true }
        return result
    }

    // This does not pretend to be a general TOML parser. Unsupported multiline
    // values are rejected rather than allowing their contents to become keys.
    static func scalarTOML(_ contents: String) throws -> [String: [String: String]] {
        var tables: [String: [String: String]] = [:]
        var table = ""
        for raw in contents.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.contains("\"\"\"") || line.contains("'''") { throw WorkbenchError.invalid("Unsupported multiline CLI configuration") }
            if line.hasPrefix("[") {
                guard let end = line.lastIndex(of: "]") else { throw WorkbenchError.invalid("Invalid CLI configuration table") }
                table = String(line[line.index(after: line.startIndex)..<end]).trimmingCharacters(in: .whitespaces)
                // Quoted profile names are supported; other tables are ignored.
                if table.hasPrefix("profiles.\"") || table.hasPrefix("profiles.'") {
                    let quoted = String(table.dropFirst(9))
                    table = "profiles." + (try quotedScalar(quoted))
                }
                continue
            }
            guard let equals = line.firstIndex(of: "=") else { throw WorkbenchError.invalid("Unsupported CLI configuration syntax") }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let rawValue = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if (rawValue.hasPrefix("[") && !rawValue.contains("]")) || (rawValue.hasPrefix("{") && !rawValue.contains("}")) {
                throw WorkbenchError.invalid("Unsupported multiline CLI configuration")
            }
            guard ["model", "model_reasoning_effort", "profile"].contains(key), table.isEmpty || table.hasPrefix("profiles.") else { continue }
            let value = try quotedScalar(rawValue)
            guard tables[table]?[key] == nil else { throw WorkbenchError.invalid("Duplicate CLI configuration key") }
            tables[table, default: [:]][key] = value
        }
        return tables
    }
    private static func quotedScalar(_ raw: String) throws -> String {
        guard let quote = raw.first, quote == "\"" || quote == "'" else { throw WorkbenchError.invalid("Unsupported CLI configuration value") }
        var escaped = false
        var end: String.Index?
        for index in raw.indices.dropFirst() {
            let char = raw[index]
            if char == quote && !escaped { end = index; break }
            if quote == "\"" && char == "\\" && !escaped { escaped = true } else { escaped = false }
        }
        guard let end else { throw WorkbenchError.invalid("Invalid CLI configuration value") }
        let suffix = raw[raw.index(after: end)...].trimmingCharacters(in: .whitespaces)
        guard suffix.isEmpty || suffix.hasPrefix("#") else { throw WorkbenchError.invalid("Invalid CLI configuration suffix") }
        if quote == "'" { return String(raw[raw.index(after: raw.startIndex)..<end]) }
        return try JSONDecoder().decode(String.self, from: Data(raw[...end].utf8))
    }
}
