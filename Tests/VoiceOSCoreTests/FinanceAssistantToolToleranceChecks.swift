import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceAssistantToolToleranceChecks: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceos-finance-tool-tolerance-" + UUID().uuidString)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: base.appendingPathComponent("library-" + UUID().uuidString),
                                     inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func currentMonth(_ now: Date = Date()) -> String {
        TimestampFormatting.monthString(now)
    }

    private func previousMonth(_ now: Date = Date()) -> String {
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .month, value: -1, to: now) ?? now
        return TimestampFormatting.monthString(date, timeZone: calendar.timeZone, calendar: calendar)
    }

    private func call(_ port: LocalFinanceAssistantToolPort, _ name: String,
                      _ argumentsJSON: String) async throws -> FinanceAssistantQueryResult {
        let output = try await port.call(FinanceAssistantToolInvocation(name: name,
                                                                        argumentsJSON: argumentsJSON))
        return output.result
    }

    private func expectError(containing fragments: [String],
                             _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("应为错误")
        } catch {
            let message = error.localizedDescription
            for fragment in fragments {
                XCTAssertTrue(message.contains(fragment),
                              "错误信息应包含「\(fragment)」，实际：\(message)")
            }
        }
    }

    func testResponsesToolKeepsOptionalParametersOutOfRequiredAndConstrainsMonthFormat() async throws {
        let port = LocalFinanceAssistantToolPort(store: try await openStore())
        let tools = try port.responsesToolPayload()
        XCTAssertEqual(tools.count, 4)
        for tool in tools {
            XCTAssertEqual(tool["strict"] as? Bool, false,
                           "strict:false 阻止网关把可选参数改写成全部必填：\(tool["name"] ?? "")")
        }

        let spend = try XCTUnwrap(tools.first { $0["name"] as? String == FinanceAssistantToolName.spendDelta })
        let spendParameters = try XCTUnwrap(spend["parameters"] as? [String: Any])
        XCTAssertEqual(Set(spendParameters["required"] as? [String] ?? []), ["month", "comparison"])
        let spendProperties = try XCTUnwrap(spendParameters["properties"] as? [String: Any])
        let month = try XCTUnwrap(spendProperties["month"] as? [String: Any])
        XCTAssertEqual(month["pattern"] as? String, "^[0-9]{4}-[0-9]{2}$")
        XCTAssertTrue((month["description"] as? String ?? "").contains("YYYY-MM"))
        XCTAssertTrue((month["description"] as? String ?? "").contains("本月"))

        let runway = try XCTUnwrap(tools.first { $0["name"] as? String == FinanceAssistantToolName.runway })
        let runwayParameters = try XCTUnwrap(runway["parameters"] as? [String: Any])
        XCTAssertEqual(Set(runwayParameters["required"] as? [String] ?? []), ["referenceMonth"])
        let runwayProperties = try XCTUnwrap(runwayParameters["properties"] as? [String: Any])
        let referenceMonth = try XCTUnwrap(runwayProperties["referenceMonth"] as? [String: Any])
        XCTAssertEqual(referenceMonth["pattern"] as? String, "^[0-9]{4}-[0-9]{2}$")
        XCTAssertTrue((referenceMonth["description"] as? String ?? "").contains("YYYY-MM"))
    }

    func testSpendDeltaResolvesCurrentMonthWordsToTheCurrentMonth() async throws {
        let store = try await openStore()
        let port = LocalFinanceAssistantToolPort(store: store)
        let direct = try await store.financeAssistantSpendDelta(month: currentMonth(),
                                                                comparison: .previousMonth)
        for word in ["本月", "这个月", "当月", "current", "current_month",
                     "this_month", "this month", "current month"] {
            let result = try await call(port, FinanceAssistantToolName.spendDelta,
                                        #"{"month":"\#(word)","comparison":"previous_month"}"#)
            XCTAssertEqual(result, .spendDelta(direct), "「\(word)」应解析为当前月")
        }
    }

    func testSpendDeltaResolvesPreviousMonthWordsToThePreviousMonth() async throws {
        let store = try await openStore()
        let port = LocalFinanceAssistantToolPort(store: store)
        let expectedMonth = previousMonth()
        let direct = try await store.financeAssistantSpendDelta(month: expectedMonth,
                                                                comparison: .previousMonth)
        for word in ["上月", "上个月", "previous", "previous_month", "last_month", "last month"] {
            let result = try await call(port, FinanceAssistantToolName.spendDelta,
                                        #"{"month":"\#(word)","comparison":"previous_month"}"#)
            XCTAssertEqual(result, .spendDelta(direct), "「\(word)」应解析为上月")
        }
    }

    func testBlankBaselineDaysAreTreatedAsAbsentWhileCustomStillRequiresThem() async throws {
        let store = try await openStore()
        let port = LocalFinanceAssistantToolPort(store: store)
        let direct = try await store.financeAssistantSpendDelta(month: "2026-11",
                                                                comparison: .previousMonth)
        let tolerant = try await call(port, FinanceAssistantToolName.spendDelta,
                                      #"{"month":"2026-11","comparison":"previous_month","baselineStartDay":"","baselineEndDay":"  "}"#)
        XCTAssertEqual(tolerant, .spendDelta(direct), "空串的可选基线日期按未提供处理")

        await expectError(containing: ["baselineStartDay"]) {
            _ = try await port.call(FinanceAssistantToolInvocation(
                name: FinanceAssistantToolName.spendDelta,
                argumentsJSON: #"{"month":"2026-11","comparison":"custom"}"#))
        }
    }

    func testUnknownMonthWordsFailWithAFormatExample() async throws {
        let store = try await openStore()
        let port = LocalFinanceAssistantToolPort(store: store)
        await expectError(containing: ["YYYY-MM", "例如 2026-12"]) {
            _ = try await port.call(FinanceAssistantToolInvocation(
                name: FinanceAssistantToolName.spendDelta,
                argumentsJSON: #"{"month":"去年","comparison":"previous_month"}"#))
        }
        await expectError(containing: ["YYYY-MM", "例如 2026-12"]) {
            _ = try await port.call(FinanceAssistantToolInvocation(
                name: FinanceAssistantToolName.runway,
                argumentsJSON: #"{"referenceMonth":"去年"}"#))
        }
    }

    func testRunwayResolvesRelativeReferenceMonth() async throws {
        let store = try await openStore()
        let port = LocalFinanceAssistantToolPort(store: store)
        for (word, expectedMonth) in [("本月", currentMonth()), ("上个月", previousMonth())] {
            let direct = try await store.financeAssistantRunway(referenceMonth: expectedMonth)
            let result = try await call(port, FinanceAssistantToolName.runway,
                                        #"{"referenceMonth":"\#(word)"}"#)
            XCTAssertEqual(result, .runway(direct), "「\(word)」应解析为 \(expectedMonth)")
        }
    }
}