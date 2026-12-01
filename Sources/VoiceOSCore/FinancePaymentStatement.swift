import CoreFoundation
import Foundation

public enum FinancePaymentStatement {
    public static func decode(_ data: Data) throws -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]),
           let text = String(data: data, encoding: .utf16) { return text }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let text = String(data: data, encoding: String.Encoding(rawValue: gb18030)) { return text }
        throw VoiceOSError("无法读取账单编码，请选择解压后的 CSV 明细")
    }

    enum Platform: String {
        case alipay, wechat

        var number: String { self == .alipay ? "交易订单号" : "交易单号" }
        var category: String { self == .alipay ? "交易分类" : "交易类型" }
        var status: String { self == .alipay ? "交易状态" : "当前状态" }

        init?(header: [String]) {
            if header.contains("交易订单号") && header.contains("交易分类") { self = .alipay }
            else if header.contains("交易单号") && header.contains("交易类型") { self = .wechat }
            else { return nil }
        }
    }

    static func parse(_ text: String) -> FinanceLedger.ParseResult {
        var result = FinanceLedger.ParseResult()
        let records: [(line: Int, fields: [String])]
        do {
            records = try csvRecords(text)
        } catch {
            result.blockingError = error.localizedDescription
            return result
        }
        guard let index = records.firstIndex(where: { Platform(header: $0.fields) != nil }),
              let platform = Platform(header: records[index].fields) else {
            result.blockingError = "未识别账单表头，请选择支付宝或微信导出的个人对账 CSV，或使用五列通用格式"
            return result
        }

        result.channel = platform == .alipay ? .alipay : .wechat
        let header = records[index].fields
        func column(_ names: String...) -> Int? { header.firstIndex { names.contains($0) } }
        guard let time = column("交易时间"), let number = column(platform.number),
              let category = column(platform.category), let status = column(platform.status),
              let direction = column("收/支", "收支", "收支类型"),
              let amount = column("金额(元)", "金额（元）", "金额") else {
            result.blockingError = "账单缺少日期、交易号、状态、收支或金额列"
            return result
        }
        let counterparty = column("交易对方")
        let description = column("商品", "商品说明")
        let originalNumber = column("原交易单号", "原交易订单号")
        let refundNumber = column("退款单号", "退款订单号")
        var firstByID: [String: FinanceTransaction] = [:]
        for (line, fields) in records.dropFirst(index + 1) {
            guard fields.contains(where: { !$0.isEmpty }) else { continue }
            if fields.count == 1, fields[0].hasPrefix("------") || fields[0].hasPrefix("共") { continue }
            guard fields.count >= header.count - (header.last == "" ? 1 : 0) else {
                result.issues.append(.init(line: line, reason: "列数不足"))
                continue
            }
            let state = fields[status]
            let rawCategory = fields[category]
            let isRefund = rawCategory.contains("退款") || state == "已退款" || state == "退款成功"
            if ["交易失败", "支付失败", "已撤销", "等待付款", "待支付", "退款失败", "已取消", "未支付", "支付中", "处理中", "退款中", "待入账", "待收款", "待退回"].contains(state)
                || (state == "交易关闭" && !isRefund) {
                continue
            }

            let dateTime = fields[time]
            let day = String(dateTime.prefix(10))
            let identifier = fields[number]
            let rawAmount = fields[amount].replacingOccurrences(of: "¥", with: "")
                .replacingOccurrences(of: "￥", with: "")
            guard let date = TimestampFormatting.dayDate(day), TimestampFormatting.dayString(date) == day,
                  !identifier.isEmpty, identifier != "/", identifier != "-",
                  let cents = FinanceLedger.cents(from: rawAmount), cents.magnitude > 0 else {
                result.issues.append(.init(line: line, reason: "日期、交易号或金额无法读取"))
                continue
            }
            let flow = fields[direction]
            let internalKinds = ["提现", "零钱提现", "零钱充值", "充值", "余额充值", "账户充值",
                                 "信用卡还款", "花呗还款", "借呗还款", "理财申购", "理财赎回", "余额宝转入", "余额宝转出"]
            let internalMovement = internalKinds.contains(rawCategory)
            let kind: FinanceTransactionKind
            let signedCents: Int64
            if isRefund && !internalMovement && (flow == "收入" || flow == "不计收支" || flow == "/") {
                kind = .refund
                signedCents = Int64(cents.magnitude)
            } else if internalMovement || flow == "不计收支" || flow == "/" {
                kind = .transfer
                signedCents = flow == "支出" ? -Int64(cents.magnitude) : Int64(cents.magnitude)
            } else if flow == "收入" || flow == "支出" {
                kind = flow == "收入" ? .income : .expense
                signedCents = kind == .income ? Int64(cents.magnitude) : -Int64(cents.magnitude)
            } else {
                result.issues.append(.init(line: line, reason: "无法判断收支方向"))
                continue
            }
            let prefix = platform.rawValue + ":"
            let original = originalNumber.map { fields[$0] }.flatMap(usableNumber)
            let refund = refundNumber.map { fields[$0] }.flatMap(usableNumber)
            let transactionID = kind == .refund
                ? prefix + "refund:" + (refund ?? identifier + ":" + dateTime + ":" + String(signedCents))
                : prefix + identifier
            let transaction = FinanceTransaction(
                transactionID: transactionID, day: day, kind: kind, amountCents: signedCents,
                category: rawCategory.isEmpty || rawCategory == "/" ? "未分类" : rawCategory,
                originalTransactionID: kind == .refund ? prefix + (original ?? identifier) : nil,
                detail: [counterparty, description].compactMap { $0.map { fields[$0] } }
                    .filter { !$0.isEmpty && $0 != "/" && $0 != "-" }.joined(separator: " · ").nilWhenEmpty
            )
            if let first = firstByID[transactionID], first != transaction {
                result.blockingError = "第 \(line) 行的交易与同一账单内另一条记录冲突"
            }
            firstByID[transactionID] = transaction
            result.rows.append(.init(line: line, transaction: transaction))
        }
        if result.rows.isEmpty && result.issues.isEmpty { result.blockingError = "这份账单没有已入账的交易" }
        return result
    }

    private static func usableNumber(_ value: String) -> String? {
        value.isEmpty || value == "/" || value == "-" ? nil : value
    }

    /// 允许引号字段中的分隔符、转义双引号和换行。行号指记录的第一行。
    private static func csvRecords(_ text: String) throws -> [(line: Int, fields: [String])] {
        var records: [(Int, [String])] = []
        var fields: [String] = []
        var field = ""
        var quoted = false
        var closedQuote = false
        var line = 1
        var start = 1
        let trimmed: String = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        for character in trimmed {
            if character == "\"" {
                if quoted {
                    quoted = false
                    closedQuote = true
                } else if closedQuote {
                    field.append(character)
                    quoted = true
                    closedQuote = false
                } else if field.isEmpty {
                    quoted = true
                } else {
                    field.append(character)
                }
            } else if character.isNewline {
                if quoted {
                    field.append("\n")
                } else {
                    fields.append(field.trimmingCharacters(in: .whitespaces))
                    records.append((start, fields))
                    fields = []
                    field = ""
                    closedQuote = false
                    start = line + 1
                }
                line += 1
            } else if character == "," && !quoted {
                fields.append(field.trimmingCharacters(in: .whitespaces))
                field = ""
                closedQuote = false
            } else {
                if closedQuote && !character.isWhitespace {
                    throw VoiceOSError("第 \(line) 行有不完整的引号字段")
                }
                if !closedQuote { field.append(character) }
            }
        }
        guard !quoted else { throw VoiceOSError("第 \(start) 行有未闭合的引号") }
        fields.append(field.trimmingCharacters(in: .whitespaces))
        records.append((start, fields))
        return records
    }
}

private extension String {
    var nilWhenEmpty: String? { isEmpty ? nil : self }
}
