import Foundation

extension VoiceOSStore {
    /// 只接受一笔确定的消费。时间以采集时间为准，避免隔夜同步改变交易日。
    public func quickExpense(_ text: String, at date: Date = Date(),
                             id: String = UUID().uuidString) throws -> FinanceTransactionCandidate {
        let day = TimestampFormatting.dayString(date)
        var body = text.filter { !$0.isWhitespace }.trimmingCharacters(in: CharacterSet(charactersIn: "。！!，,"))
        let accounts = try financeAccounts().filter {
            $0.status == .active && $0.currency == "CNY" && ($0.kind == .cash || $0.kind == .liability)
        }
        let aliases = ["招行":"招商银行", "交行":"交通银行", "白条":"京东白条", "余额宝":"余额宝",
                       "零钱通":"微信零钱通", "微信零钱":"微信零钱", "支付宝余额":"支付宝余额"]
        guard !body.isEmpty, body.count <= 100,
              body.range(of: "退|存入|存款|余额还|可用余额|没花|给我|找零|手续费|优惠|节省|剩余|余额查询|查询|还剩|收入|收到|收款|转账|转出|转入|转给|借|还款|报销|充值|提现|到账|返现|红包|余额[为是有]|昨天|前天|明天|上周|上月|没买|不买|取消|打算|准备|计划|美元|港币|美金|日元|分期|信用卡|[?？+−-]", options: .regularExpression) == nil else {
            throw VoiceOSError("只支持单笔人民币消费，其他类型请用补录或导入")
        }
        let defaults = ["微信":"微信零钱", "支付宝":"支付宝余额"]
        var names = Set<String>()
        for account in accounts {
            let short = String(account.name.prefix { $0 != "（" && $0 != "(" })
            if !short.isEmpty, body.contains(short) { names.insert(short == "交通银行活期" ? "交通银行" : short) }
        }
        for (key, value) in aliases where body.contains(key) { names.insert(value) }
        // “支付宝余额宝”中的“余额”不是第二个账户。
        if body.contains("微信零钱通") { names.remove("微信零钱") }
        if body.contains("支付宝余额宝") { names.remove("支付宝余额") }
        if names.isEmpty && !body.contains("卡") && !body.contains("银行") {
            for (key, value) in defaults where body.contains(key) { names.insert(value) }
        }
        if names.contains(where: { $0.contains("银行") }) { names.subtract(defaults.values) }
        let matching = accounts.filter { account in
            names.contains { name in account.name == name || account.name.hasPrefix(name + "（")
                || account.name.hasPrefix(name + "(") || account.name == name + "活期" }
        }
        guard names.count == 1, matching.count == 1, let account = matching.first,
              !(body.contains("微信") && body.contains("支付宝")),
              !(body.contains("卡") && !account.name.contains("银行") && !account.name.contains("卡")) else {
            throw VoiceOSError("请写明一个付款账户，例如「微信可乐 3.5」或「招行午饭 28」")
        }
        let labels = [account.name] + Array(names) + Array(aliases.keys)
        let tokens = labels + ["微信","支付宝","银行卡","今天","买了","买","支付","花了","消费","付款","支出","扣款","用了","付了"]
        for token in tokens.sorted(by: { $0.count > $1.count }) {
            body = body.replacingOccurrences(of: token, with: "")
        }
        body = body.replacingOccurrences(of: #"^(?:用|从|卡|一瓶|瓶|一杯|杯)+"#, with: "", options: .regularExpression)
        body = body.replacingOccurrences(of: #"([0-9]+)[块元]([0-9])(?:毛|角)?$"#, with: "$1.$2元", options: .regularExpression)
        if let range = body.range(of: #"[零一二三四五六七八九十百两]+[块元](?:[零一二三四五六七八九](?:毛|角)?)?$"#, options: .regularExpression) {
            let parts = body[range].split(whereSeparator: { "块元".contains($0) })
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.numberStyle = .spellOut
            if let whole = formatter.number(from: String(parts[0]).replacingOccurrences(of: "两", with: "二")) {
                let fraction = parts.count == 2 ? Array("零一二三四五六七八九").firstIndex(of: parts[1].first!) : 0
                if let fraction { body.replaceSubrange(range, with: "\(whole.intValue).\(fraction)元") }
            }
        }
        let pattern = #"^(?:([^0-9.]+?)[，,]?)?[¥￥]?([0-9]+(?:\.[0-9]{1,2})?)(?:块钱|元|块)?(?:[，,]?([^0-9.]+))?$"#
        let match = body.firstMatch(of: try Regex(pattern))
        guard let match, let amount = match[2].substring.flatMap({ FinanceLedger.cents(from: String($0)) }),
              amount > 0, amount <= 99_999_999,
              (match[1].substring == nil) != (match[3].substring == nil),
              let name = match[1].substring ?? match[3].substring,
              name.contains(where: { $0.isLetter }),
              !["元","钱","块钱","了","一笔","余额","花","块"].contains(String(name)),
              name.range(of: "银行|余额|[元块毛角]|[一二三四五六七八九十]月", options: .regularExpression) == nil,
              FinanceEntryCandidates.recurringKind(for: String(name)) == nil else {
            throw VoiceOSError("请写清用途和一笔金额，例如「微信买可乐三块五」")
        }
        return FinanceTransactionCandidate(id: "quick-" + id, source: .voice, rawText: text,
            createdAt: TimestampFormatting.isoFractional.string(from: date), accountID: account.id,
            amountCents: amount, kind: .expense, day: day, purpose: String(name))
    }
}
