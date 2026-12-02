import Foundation
import VoiceOSCore

/// 讨论端口包装：把四项只读财务工具附加到既有 Responses 讨论请求。响应出现
/// function_call 时用同一个工具端口执行，把配对的 function_call_output 追加到
/// 下一轮 input，直到模型给出最终结构化回复；没有 function_call 时把基座端口
/// 的响应原样返回，HTTP 与解析行为保持不变。
final class FinanceAssistantDiscussionPort: DiscussionModelPort, @unchecked Sendable {
    let configuration: ModelConfiguration
    let evidence: FinanceAssistantDiscussionEvidenceBox
    private let baseURL: URL
    private let apiKey: String
    private let model: String
    private let toolPort: LocalFinanceAssistantToolPort

    init(baseURL: URL, apiKey: String, model: String,
         toolPort: LocalFinanceAssistantToolPort) throws {
        let base = try ResponsesDiscussionPort(baseURL: baseURL, apiKey: apiKey, model: model)
        self.configuration = base.configuration
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.toolPort = toolPort
        self.evidence = FinanceAssistantDiscussionEvidenceBox()
    }

    func reply(_ request: DiscussionModelRequest) async throws -> DiscussionModelResponse {
        evidence.begin(attemptID: request.attemptID)
        let tools: [[String: Any]]
        do {
            tools = try toolPort.responsesToolPayload()
        } catch {
            throw ModelPortFailure.rejected("财务工具描述损坏；本轮未调用模型")
        }
        let transport = FinanceAssistantToolLoopTransport(
            base: DirectStreamingModelHTTPTransport(),
            tools: tools,
            toolPort: toolPort,
            attemptID: request.attemptID,
            evidence: evidence)
        let port = try ResponsesDiscussionPort(baseURL: baseURL, apiKey: apiKey,
                                               model: model, transport: transport)
        return try await port.reply(request)
    }
}

/// 证据按讨论尝试 ID 暂存在内存；不落库，也不进入模型请求。
final class FinanceAssistantDiscussionEvidenceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: [FinanceAssistantDiscussionEvidence]] = [:]
    private var order: [String] = []
    private var attempt: String?

    func begin(attemptID: String) {
        lock.lock()
        defer { lock.unlock() }
        attempt = attemptID
        if storage[attemptID] == nil {
            storage[attemptID] = []
            order.append(attemptID)
            while order.count > 32 {
                storage[order.removeFirst()] = nil
            }
        }
    }

    func record(_ item: FinanceAssistantDiscussionEvidence, attemptID: String) {
        lock.lock()
        storage[attemptID, default: []].append(item)
        lock.unlock()
    }

    func items(for attemptID: String) -> [FinanceAssistantDiscussionEvidence] {
        lock.lock()
        let value = storage[attemptID] ?? []
        lock.unlock()
        return value
    }

    func lastAttemptID() -> String? {
        lock.lock()
        let value = attempt
        lock.unlock()
        return value
    }
}

/// 工具结果的展示副本；json 与发给模型的 function_call_output 是同一字符串。
enum FinanceAssistantDiscussionEvidence: @unchecked Sendable {
    case spendDelta(tool: String, json: String, report: FinanceSpendDeltaReport)
    case allocatable(tool: String, json: String, report: FinanceAllocatableReport)
    case runway(tool: String, json: String, report: FinanceAssistantRunwayReport)
    case goalGaps(tool: String, json: String, report: FinanceGoalGapReport)
}

enum FinanceAssistantDiscussionEvidenceDecoder {
    /// 把 function_call_output 的信封原文解回类型化报告，供现有卡片呈现。
    static func decode(_ output: FinanceAssistantFunctionCallOutput) -> FinanceAssistantDiscussionEvidence? {
        guard let data = output.output.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tool = root["tool"] as? String,
              let result = root["result"],
              JSONSerialization.isValidJSONObject(result),
              let resultData = try? JSONSerialization.data(withJSONObject: result) else { return nil }
        let decoder = JSONDecoder()
        switch tool {
        case FinanceAssistantToolName.spendDelta:
            guard let report = try? decoder.decode(FinanceSpendDeltaReport.self, from: resultData) else { return nil }
            return .spendDelta(tool: tool, json: output.output, report: report)
        case FinanceAssistantToolName.allocatable:
            guard let report = try? decoder.decode(FinanceAllocatableReport.self, from: resultData) else { return nil }
            return .allocatable(tool: tool, json: output.output, report: report)
        case FinanceAssistantToolName.runway:
            guard let report = try? decoder.decode(FinanceAssistantRunwayReport.self, from: resultData) else { return nil }
            return .runway(tool: tool, json: output.output, report: report)
        case FinanceAssistantToolName.goalGaps:
            guard let report = try? decoder.decode(FinanceGoalGapReport.self, from: resultData) else { return nil }
            return .goalGaps(tool: tool, json: output.output, report: report)
        default:
            return nil
        }
    }
}

private struct FinanceAssistantFunctionCall {
    let callID: String
    let name: String
    let arguments: String

    init?(item: [String: Any]) {
        guard item["type"] as? String == "function_call",
              let callID = item["call_id"] as? String, !callID.isEmpty,
              let name = item["name"] as? String, !name.isEmpty,
              let arguments = item["arguments"] as? String else { return nil }
        self.callID = callID
        self.name = name
        self.arguments = arguments
    }

    /// 下一轮 input 里的调用项只保留 Responses 接受的四项，避免把响应用字段
    /// 原样回传。
    var inputItem: [String: Any] {
        ["type": "function_call", "call_id": callID, "name": name, "arguments": arguments]
    }
}

private struct FinanceAssistantToolLoopTransport: ModelHTTPTransport, @unchecked Sendable {
    static let maxRounds = 6
    let base: any ModelHTTPTransport
    let tools: [[String: Any]]
    let toolPort: LocalFinanceAssistantToolPort
    let attemptID: String
    let evidence: FinanceAssistantDiscussionEvidenceBox

    func send(_ request: URLRequest) async throws -> ModelHTTPReply {
        var current = try requestAddingTools(request)
        for round in 0..<Self.maxRounds {
            try Task.checkCancellation()
            let reply = try await base.send(current)
            guard reply.status == 200,
                  let root = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any],
                  root["status"] as? String == "completed",
                  let output = root["output"] as? [[String: Any]] else { return reply }
            let calls = output.compactMap { FinanceAssistantFunctionCall(item: $0) }
            guard !calls.isEmpty else { return reply }
            guard round + 1 < Self.maxRounds else {
                throw ModelPortFailure.rejected("财务工具调用轮次过多，未生成最终回复")
            }
            var payload = try payload(from: current)
            var input = payload["input"] as? [[String: Any]] ?? []
            for call in calls { input.append(call.inputItem) }
            for call in calls {
                try Task.checkCancellation()
                let output: String
                do {
                    let result = try await toolPort.call(callID: call.callID, name: call.name,
                                                         argumentsJSON: call.arguments)
                    if let item = FinanceAssistantDiscussionEvidenceDecoder.decode(result) {
                        evidence.record(item, attemptID: attemptID)
                    }
                    output = result.output
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // 参数错误回给模型自纠；没有 result 的信封不会生成证据卡片。
                    output = Self.toolErrorOutput(tool: call.name, error: error)
                }
                input.append(FinanceAssistantFunctionCallOutput(callID: call.callID, output: output).responsesItem)
            }
            payload["input"] = input
            payload["tools"] = tools
            let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            var next = current
            next.httpBody = body
            current = next
        }
        throw ModelPortFailure.rejected("财务工具调用轮次过多，未生成最终回复")
    }

    private func requestAddingTools(_ request: URLRequest) throws -> URLRequest {
        var payload = try payload(from: request)
        payload["tools"] = tools
        let anchor = Self.dateAnchor()
        payload["instructions"] = (payload["instructions"] as? String).map { "\($0)\n\(anchor)" } ?? anchor
        var result = request
        result.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return result
    }

    private static func dateAnchor(now: Date = Date(), calendar: Calendar = .current) -> String {
        let day = TimestampFormatting.dayString(now, timeZone: calendar.timeZone, calendar: calendar)
        let month = TimestampFormatting.monthString(now, timeZone: calendar.timeZone, calendar: calendar)
        return "今天是 \(day)（\(calendar.timeZone.identifier)）。调用财务工具时月份参数使用 YYYY-MM，例如 \(month)；不要使用相对说法。"
    }

    private static func toolErrorOutput(tool: String, error: any Error) -> String {
        let payload: [String: String] = ["tool": tool, "error": error.localizedDescription]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return #"{"tool":"\#(tool)","error":"财务工具查询未完成"}"#
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func payload(from request: URLRequest) throws -> [String: Any] {
        guard let body = request.httpBody,
              let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw ModelPortFailure.rejected("讨论请求无法附加财务工具")
        }
        return payload
    }
}