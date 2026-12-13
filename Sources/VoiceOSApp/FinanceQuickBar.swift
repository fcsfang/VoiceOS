import Carbon
import SwiftUI
import VoiceOSCore
import VoiceOSPlatform

extension GlobalHotKey {
    static let quickExpense = GlobalHotKey(identifier: 4, keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | optionKey))
}

extension ControlCenter {
    func undoExpense(_ id: String) async {
        guard let store else { return }
        do {
            try await store.undoFinanceEntry(id)
            expenseNotice = "已撤销，账面余额已重新计算"
            financeRevision = UUID()
        } catch { expenseNotice = error.localizedDescription }
    }

    func recordExpense(_ text: String, at date: Date = Date(), id: String = UUID().uuidString) async throws {
        guard let store else { throw VoiceOSError("账本尚未就绪") }
        let item = try await store.quickExpense(text, at: date, id: id)
        let account = try await store.financeAccounts().first { $0.id == item.accountID }
        _ = try await store.confirmFinanceEntryCandidate(.transaction(item))
        financeRevision = UUID()
        expenseNotice = "已记入 " + (account?.name ?? "")
        if let account, let checked = try? await store.latestFinanceBalanceObservation(accountID: account.id),
           let current = try? await store.financeLiveBalance(checked, kind: account.kind) {
            expenseNotice += (account.kind == .cash ? " · 账面余额 " : " · 账面待还 ")
                + FinanceMoney.currencyText(cents: current.amountCents, currency: account.currency, hidden: financeAmountsHidden)
        } else { expenseNotice += " · 请到资产页核对余额" }
    }
}

struct FinanceQuickBar: View {
    @ObservedObject var model: ControlCenter
    @State private var text = ""
    @State private var editing: FinancePhoneItem?
    @State private var screenshot: FinancePhoneItem?
    @State private var busy = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.financeAmountsHidden {
                if !model.phoneIssue.isEmpty { Text(model.phoneIssue) }
                if let item = model.phonePending.first {
                    HStack {
                        Text("手机待核对（\(model.phonePending.count)）")
                        Text(item.text ?? "支付截图").lineLimit(1)
                        Spacer()
                        Button("核对") {
                            if let input = item.text { editing = item; text = input; focused = true }
                            else { screenshot = item }
                        }.buttonStyle(.workspaceSecondaryCompact)
                        Button("跳过") {
                            do {
                                try model.archivePhoneItem(item)
                                if editing == item { editing = nil; text = "" }
                            } catch { model.expenseNotice = "归档失败，请检查 iCloud" }
                        }.buttonStyle(.workspaceSecondaryCompact)
                    }
                }
                HStack {
                    TextField("微信买可乐三块五，或招行午饭 28", text: $text)
                        .workspaceFieldSurface().focused($focused)
                        .onSubmit { record() }
                        .accessibilityLabel("一句话记账")
                        .disabled(busy)
                    if let editing {
                        Text(WorkspaceDateLabels.relativeDay(editing.date))
                        Button("取消") { self.editing = nil; text = "" }
                    }
                    Button("记一笔") { record() }.buttonStyle(.workspacePrimary)
                        .disabled(busy || text.isEmpty)
                }
                if !model.expenseNotice.isEmpty {
                    Text(model.expenseNotice).vosFont(WorkspaceText.meta)
                }
            }
        }
        .sheet(item: $screenshot) { item in
            VStack {
                HStack {
                    Text("手机截图 · 请核对账户、金额和日期").font(.headline)
                    Spacer()
                    Button("关闭") { screenshot = nil }
                }
                ScrollView {
                    FinanceEntryCaptureView(model: model, phoneItem: item) {
                        do {
                            try model.archivePhoneItem(item)
                            model.expenseNotice = "手机截图已核对"
                            screenshot = nil
                        } catch { model.expenseNotice = "已记账，归档失败，请跳过此截图" }
                        model.financeRevision = UUID()
                    }
                }
            }.padding().frame(minWidth: 720, minHeight: 560)
        }
        .task(id: model.expenseNotice) {
            guard !model.expenseNotice.isEmpty else { return }
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { model.expenseNotice = "" }
        }
        .onChange(of: model.financeJump, initial: true) { _, jump in
            if jump { focused = true; model.financeJump = false }
        }
    }

    private func record() {
        guard !busy, !text.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if let editing {
                    try await model.recordExpense(text, at: editing.date, id: editing.id)
                    try model.archivePhoneItem(editing)
                    self.editing = nil
                } else {
                    try await model.recordExpense(text)
                }
                text = ""
            } catch { model.expenseNotice = error.localizedDescription }
        }
    }
}
