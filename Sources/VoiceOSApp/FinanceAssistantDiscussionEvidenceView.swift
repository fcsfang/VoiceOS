import SwiftUI
import VoiceOSCore

/// 讨论回复下方的财务证据。卡片与证据折叠区来自 FinanceAssistantEvidenceCards；
/// 这里只把 function_call 的返回报告映射回现有卡片，不重复查询与计算。
struct FinanceAssistantDiscussionEvidenceView: View {
    let evidence: [FinanceAssistantDiscussionEvidence]
    let amountHidden: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            ForEach(Array(evidence.enumerated()), id: \.offset) { _, item in
                card(item)
            }
        }
    }

    @ViewBuilder private func card(_ item: FinanceAssistantDiscussionEvidence) -> some View {
        switch item {
        case .spendDelta(let tool, let json, let report):
            spendDeltaCard(tool: tool, json: json, report: report)
        case .allocatable(let tool, let json, let report):
            allocatableCard(tool: tool, json: json, report: report)
        case .runway(let tool, let json, let report):
            runwayCard(tool: tool, json: json, report: report)
        case .goalGaps(let tool, let json, let report):
            goalGapsCard(tool: tool, json: json, report: report)
        }
    }

    private func spendDeltaCard(tool: String, json: String,
                                report: FinanceSpendDeltaReport) -> some View {
        let evidence = FinanceAssistantEvidence(tool: tool, json: json, report: report)
        let month = String(report.period.startDay.prefix(7))
        return FinanceAssistantSpendDeltaCard(
            month: .constant(month),
            monthChoices: [month],
            comparison: .constant(FinanceAssistantComparisonChoice(report.comparison)),
            customStart: .constant(TimestampFormatting.dayDate(report.baseline.startDay) ?? Date()),
            customEnd: .constant(TimestampFormatting.dayDate(report.baseline.endDay) ?? Date()),
            state: .ready(evidence),
            amountHidden: amountHidden,
            retry: {},
            showsControls: false)
    }

    private func allocatableCard(tool: String, json: String,
                                 report: FinanceAllocatableReport) -> some View {
        let evidence = FinanceAssistantEvidence(tool: tool, json: json, report: report)
        return FinanceAssistantAllocatableCard(state: .ready(evidence),
                                               amountHidden: amountHidden,
                                               retry: {})
    }

    private func runwayCard(tool: String, json: String,
                            report: FinanceAssistantRunwayReport) -> some View {
        let evidence = FinanceAssistantEvidence(tool: tool, json: json, report: report)
        return FinanceAssistantRunwayCard(
            referenceMonth: .constant(report.referenceMonth),
            monthChoices: [report.referenceMonth],
            sampleMonths: .constant(max(1, report.sampleMonths.count)),
            state: .ready(evidence),
            amountHidden: amountHidden,
            retry: {},
            showsControls: false)
    }

    private func goalGapsCard(tool: String, json: String,
                              report: FinanceGoalGapReport) -> some View {
        let evidence = FinanceAssistantEvidence(tool: tool, json: json, report: report)
        return FinanceAssistantGoalGapsCard(state: .ready(evidence),
                                            amountHidden: amountHidden,
                                            retry: {})
    }
}

private extension FinanceAssistantComparisonChoice {
    init(_ basis: FinanceSpendComparisonBasis) {
        switch basis {
        case .previousMonth: self = .previousMonth
        case .yearAgo: self = .yearAgo
        case .custom: self = .custom
        }
    }
}