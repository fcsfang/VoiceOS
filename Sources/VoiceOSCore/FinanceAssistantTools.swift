import Foundation

/// 一个只读财务工具的 Responses function tool 描述符。
/// parametersJSON 是 JSON Schema 对象文本；responsesTool() 把它变成 payload["tools"] 的一项。
public struct FinanceAssistantToolDefinition: Equatable, Sendable {
    public let name: String
    public let description: String
    public let parametersJSON: String

    public init(name: String, description: String, parametersJSON: String) {
        self.name = name
        self.description = description
        self.parametersJSON = parametersJSON
    }

    public func responsesTool() throws -> [String: Any] {
        guard let data = parametersJSON.data(using: .utf8),
              let parameters = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VoiceOSError("工具参数描述损坏")
        }
        return ["type": "function", "name": name, "description": description,
                "strict": false, "parameters": parameters]
    }
}

public enum FinanceAssistantToolName {
    public static let spendDelta = "finance_spend_delta"
    public static let allocatable = "finance_allocatable"
    public static let runway = "finance_runway"
    public static let goalGaps = "finance_goal_gaps"
}

public enum FinanceAssistantToolDefinitions {
    public static let all: [FinanceAssistantToolDefinition] = [
        FinanceAssistantToolDefinition(
            name: FinanceAssistantToolName.spendDelta,
            description: "只读查询某月开支变化。返回本期、上期、差额，以及按类别逐项列出的差额构成，每项带本期与上期的交易标识。金额单位为整数分，全部由本地程序计算。",
            parametersJSON: #"{"type":"object","properties":{"month":{"type":"string","description":"必填；YYYY-MM 格式，例如 2026-12；工具也能识别「本月」「上个月」等相对说法","pattern":"^[0-9]{4}-[0-9]{2}$"},"comparison":{"type":"string","enum":["previous_month","year_ago","custom"],"description":"previous_month 环比上月，year_ago 同比去年同月，custom 使用自定义基线区间"},"baselineStartDay":{"type":"string","description":"自定义基线的开始日，含；YYYY-MM-DD"},"baselineEndDay":{"type":"string","description":"自定义基线的结束日，不含；YYYY-MM-DD"}},"required":["month","comparison"],"additionalProperties":false}"#),
        FinanceAssistantToolDefinition(
            name: FinanceAssistantToolName.allocatable,
            description: "只读查询当前可分配额度：已核对现金减待付账单、近期必要生活费和应急储备。返回各项金额、现金余额观测标识、预留标识、数据日期与缺失信息。金额单位为整数分。",
            parametersJSON: #"{"type":"object","properties":{},"required":[],"additionalProperties":false}"#),
        FinanceAssistantToolDefinition(
            name: FinanceAssistantToolName.runway,
            description: "只读估算失去收入后的支撑月数：已核对现金除以近期月均必要支出。返回各月必要支出样本、样本月份与缺失信息。金额单位为整数分。",
            parametersJSON: #"{"type":"object","properties":{"referenceMonth":{"type":"string","description":"必填；YYYY-MM 格式，例如 2026-12；工具也能识别「本月」「上个月」等相对说法","pattern":"^[0-9]{4}-[0-9]{2}$"},"sampleMonths":{"type":"integer","minimum":1,"maximum":24,"description":"参与月均的最近月份数，默认 3"}},"required":["referenceMonth"],"additionalProperties":false}"#),
        FinanceAssistantToolDefinition(
            name: FinanceAssistantToolName.goalGaps,
            description: "只读查询全部有效财务目标的目标资产、合格可投资资产与缺口。缺口为目标资产减合格资产；缺估值时缺口为空并列出缺失账户。金额单位为整数分。",
            parametersJSON: #"{"type":"object","properties":{},"required":[],"additionalProperties":false}"#)
    ]
}

public struct FinanceAssistantToolInvocation: Equatable, Sendable {
    public let name: String
    public let argumentsJSON: String

    public init(name: String, argumentsJSON: String) {
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

public enum FinanceAssistantQueryResult: Equatable, Sendable {
    case spendDelta(FinanceSpendDeltaReport)
    case allocatable(FinanceAllocatableReport)
    case runway(FinanceAssistantRunwayReport)
    case goalGaps(FinanceGoalGapReport)

    public var toolName: String {
        switch self {
        case .spendDelta: return FinanceAssistantToolName.spendDelta
        case .allocatable: return FinanceAssistantToolName.allocatable
        case .runway: return FinanceAssistantToolName.runway
        case .goalGaps: return FinanceAssistantToolName.goalGaps
        }
    }
}

/// 工具调用的证据包：tool 与本地计算出的报告。encodedJSON() 的文本应原样交给模型。
public struct FinanceAssistantToolOutput: Equatable, Sendable {
    public let tool: String
    public let result: FinanceAssistantQueryResult

    init(result: FinanceAssistantQueryResult) {
        self.tool = result.toolName
        self.result = result
    }

    public func encodedJSON() throws -> String {
        let encoder = StableJSON.makeEncoder()
        switch result {
        case .spendDelta(let report):
            return String(decoding: try encoder.encode(
                FinanceAssistantToolEnvelope(tool: tool, result: report)), as: UTF8.self)
        case .allocatable(let report):
            return String(decoding: try encoder.encode(
                FinanceAssistantToolEnvelope(tool: tool, result: report)), as: UTF8.self)
        case .runway(let report):
            return String(decoding: try encoder.encode(
                FinanceAssistantToolEnvelope(tool: tool, result: report)), as: UTF8.self)
        case .goalGaps(let report):
            return String(decoding: try encoder.encode(
                FinanceAssistantToolEnvelope(tool: tool, result: report)), as: UTF8.self)
        }
    }
}

private struct FinanceAssistantToolEnvelope<Result: Encodable>: Encodable {
    let tool: String
    let result: Result
}

/// 一次 function_call 的应答；responsesItem 可直接追加到下一次 Responses 请求的 input。
public struct FinanceAssistantFunctionCallOutput: Equatable, Sendable {
    public let callID: String
    public let output: String

    public init(callID: String, output: String) {
        self.callID = callID
        self.output = output
    }

    public var responsesItem: [String: Any] {
        ["type": "function_call_output", "call_id": callID, "output": output]
    }
}

/// 助手通道的只读财务工具端口。实现只返回程序计算的数字与证据，不写账本。
public protocol FinanceAssistantToolPort: Sendable {
    var definitions: [FinanceAssistantToolDefinition] { get }
    func call(_ invocation: FinanceAssistantToolInvocation) async throws -> FinanceAssistantToolOutput
}

public extension FinanceAssistantToolPort {
    /// 传给 Responses 请求 payload["tools"] 的函数工具列表。
    func responsesToolPayload() throws -> [[String: Any]] {
        try definitions.map { try $0.responsesTool() }
    }

    /// 执行一个 function_call 并返回匹配的 function_call_output 项。
    func call(callID: String, name: String,
              argumentsJSON: String) async throws -> FinanceAssistantFunctionCallOutput {
        let output = try await call(FinanceAssistantToolInvocation(name: name, argumentsJSON: argumentsJSON))
        return FinanceAssistantFunctionCallOutput(callID: callID, output: try output.encodedJSON())
    }
}

public struct LocalFinanceAssistantToolPort: FinanceAssistantToolPort {
    public let store: VoiceOSStore
    public let definitions: [FinanceAssistantToolDefinition] = FinanceAssistantToolDefinitions.all

    public init(store: VoiceOSStore) { self.store = store }

    public func call(_ invocation: FinanceAssistantToolInvocation) async throws -> FinanceAssistantToolOutput {
        switch invocation.name {
        case FinanceAssistantToolName.spendDelta:
            let arguments = try decodeArguments(FinanceSpendDeltaArguments.self, from: invocation)
            let comparison = try spendComparison(arguments.comparison,
                                                 startDay: trimmedOptional(arguments.baselineStartDay),
                                                 endDay: trimmedOptional(arguments.baselineEndDay))
            let report = try await store.financeAssistantSpendDelta(
                month: try normalizedMonth(arguments.month), comparison: comparison)
            return FinanceAssistantToolOutput(result: .spendDelta(report))
        case FinanceAssistantToolName.allocatable:
            try requireNoArguments(invocation)
            return FinanceAssistantToolOutput(result: .allocatable(try await store.financeAssistantAllocatable()))
        case FinanceAssistantToolName.runway:
            let arguments = try decodeArguments(FinanceRunwayArguments.self, from: invocation)
            let sampleMonths = arguments.sampleMonths ?? 3
            guard (1...24).contains(sampleMonths) else {
                throw VoiceOSError("样本月数应在 1 到 24 之间")
            }
            let report = try await store.financeAssistantRunway(
                referenceMonth: try normalizedMonth(arguments.referenceMonth),
                sampleMonthCount: sampleMonths)
            return FinanceAssistantToolOutput(result: .runway(report))
        case FinanceAssistantToolName.goalGaps:
            try requireNoArguments(invocation)
            return FinanceAssistantToolOutput(result: .goalGaps(try await store.financeAssistantGoalGaps()))
        default:
            throw VoiceOSError("未知财务工具：\(invocation.name)")
        }
    }

    private struct FinanceSpendDeltaArguments: Decodable {
        let month: String
        let comparison: String
        let baselineStartDay: String?
        let baselineEndDay: String?
    }

    private struct FinanceRunwayArguments: Decodable {
        let referenceMonth: String
        let sampleMonths: Int?
    }

    private func decodeArguments<T: Decodable>(_ type: T.Type,
                                               from invocation: FinanceAssistantToolInvocation) throws -> T {
        let text = invocation.argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let data = text.data(using: .utf8) else {
            throw VoiceOSError("工具参数为空")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw VoiceOSError("工具参数格式不符")
        }
    }

    private func requireNoArguments(_ invocation: FinanceAssistantToolInvocation) throws {
        let text = invocation.argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let data = text.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any], object.isEmpty else {
            throw VoiceOSError("工具参数应为空对象")
        }
    }

    private func spendComparison(_ raw: String, startDay: String?,
                                 endDay: String?) throws -> FinanceSpendComparison {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "previous_month":
            guard startDay == nil, endDay == nil else {
                throw VoiceOSError("环比不需要自定义区间")
            }
            return .previousMonth
        case "year_ago":
            guard startDay == nil, endDay == nil else {
                throw VoiceOSError("同比不需要自定义区间")
            }
            return .yearAgo
        case "custom":
            guard let start = startDay, let end = endDay else {
                throw VoiceOSError("自定义比较需要 baselineStartDay 与 baselineEndDay")
            }
            return .custom(try FinanceAssistantRange(startDay: start, endDay: end))
        default:
            throw VoiceOSError("不支持的比较口径")
        }
    }

    /// 网关会把可选参数改写成必填，模型在空字符串里表达「没给」。
    private func trimmedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// 模型不掌握日期，相对说法在边界解析为 YYYY-MM，失败时给出可操作的格式示例。
    private func normalizedMonth(_ raw: String) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if FinanceLedger.validMonthKey(text) { return text }
        let calendar = Calendar.current
        let now = Date()
        let offset: Int?
        switch text.lowercased() {
        case "本月", "这个月", "当月", "current", "current_month",
             "this_month", "this month", "current month":
            offset = 0
        case "上月", "上个月", "previous", "previous_month", "last_month", "last month":
            offset = -1
        default:
            offset = nil
        }
        if let offset, let date = calendar.date(byAdding: .month, value: offset, to: now) {
            return TimestampFormatting.monthString(date, timeZone: calendar.timeZone, calendar: calendar)
        }
        throw VoiceOSError("月份「\(text)」无法识别；请使用 YYYY-MM，例如 2026-12。")
    }
}