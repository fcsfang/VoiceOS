import Foundation
import VoiceOSCore

/// 由设置页维护的文本模型地址、型号和思考强度。密钥由本地凭据文件保存。
public struct TextModelConfiguration: Codable, Equatable, Sendable {
    public var baseURL: String
    public var model: String
    public var noteEffort: String
    public var topicEffort: String
    /// 完整转写核对与整理脚本的思考强度；旧配置没有这一项时按 high 解码。
    public var reviewEffort: String
    public static let defaultsKey = "voiceos.textModel.internal.v1"

    public init(baseURL: String, model: String = LocalTextModel.defaultModel,
                noteEffort: String = "high", topicEffort: String = "high", reviewEffort: String = "high") {
        self.baseURL = baseURL; self.model = model
        self.noteEffort = noteEffort; self.topicEffort = topicEffort
        self.reviewEffort = reviewEffort
    }

    private enum CodingKeys: String, CodingKey { case baseURL, model, noteEffort, topicEffort, reviewEffort }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        baseURL = try container.decode(String.self, forKey: .baseURL)
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? LocalTextModel.defaultModel
        noteEffort = try container.decodeIfPresent(String.self, forKey: .noteEffort) ?? "high"
        topicEffort = try container.decodeIfPresent(String.self, forKey: .topicEffort) ?? "high"
        reviewEffort = try container.decodeIfPresent(String.self, forKey: .reviewEffort) ?? "high"
    }

    public static func load() -> TextModelConfiguration? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let config = try? JSONDecoder().decode(TextModelConfiguration.self, from: data) else { return nil }
        return config
    }

    public func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    public static func clear() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    /// 由设置页输入组装并校验地址；无效返回 nil。尾部多余的 `/` 会被规范掉，
/// 与端口策略要求的精确 `https://主机/v1` 一致。
    public func validated() -> TextModelConfiguration? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil else { return nil }
        var copy = self
        copy.baseURL = trimmed
        return copy
    }
}

/// 本地模型凭据与服务地址绑定，独立于 SQLite、迁移包和 UserDefaults。
public enum TextModelCredentialFile {
    private struct Credential: Codable {
        let serviceAddress: URL
        let apiKey: String
    }

    private static func file(in root: URL) -> URL {
        root.appendingPathComponent("ModelCredentials", isDirectory: true)
            .appendingPathComponent("text-model.json", isDirectory: false)
    }

    public static func apiKey(for address: URL, in root: URL) -> String? {
        guard let data = try? Data(contentsOf: file(in: root)),
              let entry = try? JSONDecoder().decode(Credential.self, from: data),
              entry.serviceAddress == address, !entry.apiKey.isEmpty else { return nil }
        return entry.apiKey
    }

    public static func save(_ key: String, for address: URL, in root: URL) throws {
        guard !key.isEmpty, TextModelHostPolicy.isAllowed(address) else {
            throw VoiceOSError("服务地址或模型密钥无效")
        }
        let url = file(in: root)
        let directory = url.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let data = try JSONEncoder().encode(Credential(serviceAddress: address, apiKey: key))
        try data.write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func clear(in root: URL) throws {
        do {
            try FileManager.default.removeItem(at: file(in: root))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }
}
