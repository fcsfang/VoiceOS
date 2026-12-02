import Foundation
import SwiftUI
import VoiceOSCore

/// 财务助手的本地查询证据面板。四个查询各自取数，数字与证据 JSON 都来自
/// LocalFinanceAssistantToolPort；右侧讨论通道用同一端口执行 function_call，
/// 本视图自身不发送任何数据。
struct FinanceAssistantPanelView: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool

    @State private var refreshToken = UUID()
    @State private var spendMonth = FinanceAssistantPanelDefaults.currentMonth
    @State private var comparison: FinanceAssistantComparisonChoice = .previousMonth
    @State private var customStart = FinanceAssistantPanelDefaults.previousMonthStart
    @State private var customEnd = FinanceAssistantPanelDefaults.currentMonthStart
    @State private var spendState: FinanceAssistantCardState<FinanceAssistantEvidence<FinanceSpendDeltaReport>> = .loading
    @State private var allocatableState: FinanceAssistantCardState<FinanceAssistantEvidence<FinanceAllocatableReport>> = .loading
    @State private var runwayMonth = FinanceAssistantPanelDefaults.currentMonth
    @State private var sampleMonths = 3
    @State private var runwayState: FinanceAssistantCardState<FinanceAssistantEvidence<FinanceAssistantRunwayReport>> = .loading
    @State private var goalGapsState: FinanceAssistantCardState<FinanceAssistantEvidence<FinanceGoalGapReport>> = .loading

    init(model: ControlCenter, amountHidden: Bool = false) {
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            WorkspaceSectionHeading(title: "财务助手证据") {
                Button("刷新", systemImage: "arrow.clockwise") { refreshToken = UUID() }
                    .buttonStyle(.workspaceSecondaryCompact)
                    .accessibilityIdentifier("finance.assistant.refresh")
            }
            Text("只读本地查询，不经过模型；数字与证据 JSON 由本地程序计算，与助手工具返回一致。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
            spendDeltaCard
                .task(id: spendKey) { await loadSpendDelta() }
            allocatableCard
                .task(id: refreshToken) { await loadAllocatable() }
            runwayCard
                .task(id: runwayKey) { await loadRunway() }
            goalGapsCard
                .task(id: refreshToken) { await loadGoalGaps() }
        }
    }

    private var monthChoices: [String] {
        FinanceAssistantPanelDefaults.recentMonths(including: [spendMonth, runwayMonth])
    }

    private var spendDeltaCard: some View {
        FinanceAssistantSpendDeltaCard(
            month: $spendMonth,
            monthChoices: monthChoices,
            comparison: $comparison,
            customStart: $customStart,
            customEnd: $customEnd,
            state: spendState,
            amountHidden: amountHidden,
            retry: { Task { await loadSpendDelta() } })
    }

    private var allocatableCard: some View {
        FinanceAssistantAllocatableCard(
            state: allocatableState,
            amountHidden: amountHidden,
            retry: { Task { await loadAllocatable() } })
    }

    private var runwayCard: some View {
        FinanceAssistantRunwayCard(
            referenceMonth: $runwayMonth,
            monthChoices: monthChoices,
            sampleMonths: $sampleMonths,
            state: runwayState,
            amountHidden: amountHidden,
            retry: { Task { await loadRunway() } })
    }

    private var goalGapsCard: some View {
        FinanceAssistantGoalGapsCard(
            state: goalGapsState,
            amountHidden: amountHidden,
            retry: { Task { await loadGoalGaps() } })
    }

    private var spendKey: FinanceAssistantSpendKey {
        FinanceAssistantSpendKey(
            month: spendMonth,
            comparison: comparison,
            customStartDay: TimestampFormatting.dayString(customStart),
            customEndDay: TimestampFormatting.dayString(customEnd),
            refreshToken: refreshToken)
    }

    private var runwayKey: FinanceAssistantRunwayKey {
        FinanceAssistantRunwayKey(
            referenceMonth: runwayMonth,
            sampleMonths: sampleMonths,
            refreshToken: refreshToken)
    }

    private func loadSpendDelta() async {
        spendState = .loading
        guard let store = model.store else {
            spendState = .failed("资料库尚未打开，无法查询开支变化")
            return
        }
        do {
            let evidence = try await FinanceAssistantPanelLoader.spendDelta(
                store: store,
                month: spendMonth,
                comparison: comparison,
                customStartDay: TimestampFormatting.dayString(customStart),
                customEndDay: TimestampFormatting.dayString(customEnd))
            guard !Task.isCancelled else { return }
            spendState = .ready(evidence)
        } catch {
            guard !Task.isCancelled else { return }
            spendState = .failed(error.localizedDescription)
        }
    }

    private func loadAllocatable() async {
        allocatableState = .loading
        guard let store = model.store else {
            allocatableState = .failed("资料库尚未打开，无法查询可分配额度")
            return
        }
        do {
            let evidence = try await FinanceAssistantPanelLoader.allocatable(store: store)
            guard !Task.isCancelled else { return }
            allocatableState = .ready(evidence)
        } catch {
            guard !Task.isCancelled else { return }
            allocatableState = .failed(error.localizedDescription)
        }
    }

    private func loadRunway() async {
        runwayState = .loading
        guard let store = model.store else {
            runwayState = .failed("资料库尚未打开，无法查询支撑月数")
            return
        }
        do {
            let evidence = try await FinanceAssistantPanelLoader.runway(
                store: store,
                referenceMonth: runwayMonth,
                sampleMonths: sampleMonths)
            guard !Task.isCancelled else { return }
            runwayState = .ready(evidence)
        } catch {
            guard !Task.isCancelled else { return }
            runwayState = .failed(error.localizedDescription)
        }
    }

    private func loadGoalGaps() async {
        goalGapsState = .loading
        guard let store = model.store else {
            goalGapsState = .failed("资料库尚未打开，无法查询目标差距")
            return
        }
        do {
            let evidence = try await FinanceAssistantPanelLoader.goalGaps(store: store)
            guard !Task.isCancelled else { return }
            goalGapsState = .ready(evidence)
        } catch {
            guard !Task.isCancelled else { return }
            goalGapsState = .failed(error.localizedDescription)
        }
    }
}

// MARK: - 查询输入与取数

private struct FinanceAssistantSpendKey: Equatable {
    let month: String
    let comparison: FinanceAssistantComparisonChoice
    let customStartDay: String
    let customEndDay: String
    let refreshToken: UUID
}

private struct FinanceAssistantRunwayKey: Equatable {
    let referenceMonth: String
    let sampleMonths: Int
    let refreshToken: UUID
}

enum FinanceAssistantComparisonChoice: String, CaseIterable, Identifiable {
    case previousMonth = "previous_month"
    case yearAgo = "year_ago"
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .previousMonth: return "环比上月"
        case .yearAgo: return "同比去年同月"
        case .custom: return "自定义基线"
        }
    }
}

/// 一次查询的结果包：报告字段用于呈现，json 是工具端口的规范信封原文。
struct FinanceAssistantEvidence<Report> {
    let tool: String
    let json: String
    let report: Report
}

enum FinanceAssistantCardState<Value> {
    case loading
    case ready(Value)
    case failed(String)
}

enum FinanceAssistantPanelDefaults {
    static var currentMonth: String {
        TimestampFormatting.monthString(Date())
    }

    static var currentMonthStart: Date {
        Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    }

    static var previousMonthStart: Date {
        Calendar.current.date(byAdding: .month, value: -1, to: currentMonthStart) ?? currentMonthStart
    }

    static func recentMonths(including extra: [String], count: Int = 24) -> [String] {
        let calendar = Calendar.current
        var months: [String] = []
        for offset in 0..<count {
            if let date = calendar.date(byAdding: .month, value: -offset, to: currentMonthStart) {
                months.append(TimestampFormatting.monthString(date))
            }
        }
        for month in extra where !months.contains(month) {
            months.insert(month, at: 0)
        }
        return months
    }
}

/// 视图的取数入口：与助手工具走同一条端口调用，展示值与证据 JSON 因此同源。
enum FinanceAssistantPanelLoader {
    static func spendDelta(store: VoiceOSStore, month: String,
                           comparison: FinanceAssistantComparisonChoice,
                           customStartDay: String, customEndDay: String) async throws
        -> FinanceAssistantEvidence<FinanceSpendDeltaReport> {
        var arguments: [String: Any] = ["month": month, "comparison": comparison.rawValue]
        if comparison == .custom {
            guard customStartDay < customEndDay else {
                throw FinanceAssistantPanelError(message: "自定义基线需要开始日早于结束日")
            }
            arguments["baselineStartDay"] = customStartDay
            arguments["baselineEndDay"] = customEndDay
        }
        let output = try await call(store: store, name: FinanceAssistantToolName.spendDelta,
                                    arguments: arguments)
        guard case .spendDelta(let report) = output.result else {
            throw FinanceAssistantPanelError(message: "工具返回类型不符")
        }
        return FinanceAssistantEvidence(tool: output.tool, json: try output.encodedJSON(), report: report)
    }

    static func allocatable(store: VoiceOSStore) async throws
        -> FinanceAssistantEvidence<FinanceAllocatableReport> {
        let output = try await call(store: store, name: FinanceAssistantToolName.allocatable,
                                    arguments: [:])
        guard case .allocatable(let report) = output.result else {
            throw FinanceAssistantPanelError(message: "工具返回类型不符")
        }
        return FinanceAssistantEvidence(tool: output.tool, json: try output.encodedJSON(), report: report)
    }

    static func runway(store: VoiceOSStore, referenceMonth: String, sampleMonths: Int) async throws
        -> FinanceAssistantEvidence<FinanceAssistantRunwayReport> {
        guard (1...24).contains(sampleMonths) else {
            throw FinanceAssistantPanelError(message: "样本月数应在 1 到 24 之间")
        }
        let output = try await call(store: store, name: FinanceAssistantToolName.runway,
                                    arguments: ["referenceMonth": referenceMonth,
                                                "sampleMonths": sampleMonths])
        guard case .runway(let report) = output.result else {
            throw FinanceAssistantPanelError(message: "工具返回类型不符")
        }
        return FinanceAssistantEvidence(tool: output.tool, json: try output.encodedJSON(), report: report)
    }

    static func goalGaps(store: VoiceOSStore) async throws
        -> FinanceAssistantEvidence<FinanceGoalGapReport> {
        let output = try await call(store: store, name: FinanceAssistantToolName.goalGaps,
                                    arguments: [:])
        guard case .goalGaps(let report) = output.result else {
            throw FinanceAssistantPanelError(message: "工具返回类型不符")
        }
        return FinanceAssistantEvidence(tool: output.tool, json: try output.encodedJSON(), report: report)
    }

    private static func call(store: VoiceOSStore, name: String,
                             arguments: [String: Any]) async throws -> FinanceAssistantToolOutput {
        let data = try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
        let argumentsJSON = String(decoding: data, as: UTF8.self)
        let port = LocalFinanceAssistantToolPort(store: store)
        return try await port.call(FinanceAssistantToolInvocation(name: name,
                                                                  argumentsJSON: argumentsJSON))
    }
}

struct FinanceAssistantPanelError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}