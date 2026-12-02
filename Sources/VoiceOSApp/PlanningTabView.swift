import SwiftUI
import VoiceOSCore

/// 图 6 的规划页装配。预测轨迹在上；周期款项紧随其后，因为曲线的跳变由
/// 这些事件解释；十年与二十年目标与长期情景按任务书放在同页末尾。
struct PlanningTabView: View {
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool
    private let openAssets: (() -> Void)?
    @State private var forecastRefresh = UUID()

    init(model: ControlCenter, amountHidden: Bool, openAssets: (() -> Void)? = nil) {
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
        self.openAssets = openAssets
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
                WorkspaceSectionHeading("现金流预测")
                FinanceCashFlowPlanView(model: model, amountHidden: amountHidden, openAssets: openAssets)
                    .id(forecastRefresh)
            }
            FinanceRecurringEventsSection(model: model, amountHidden: amountHidden) {
                forecastRefresh = UUID()
            }
            FinanceGoalsView(model: model, amountHidden: amountHidden)
            FinanceScenarioView(model: model, amountHidden: amountHidden)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}