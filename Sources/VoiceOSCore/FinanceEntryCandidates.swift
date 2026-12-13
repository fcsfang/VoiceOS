import Foundation

/// 补录候选的来源。
public enum FinanceEntryCandidateSource: String, Codable, Sendable, Equatable {
    case voice, screenshot
}

/// 补录只写这三类交易；退款沿用账单导入的退款关联。
public enum FinanceEntryCandidateKind: String, Codable, Sendable, Equatable {
    case expense, income, transfer
}

public enum FinanceEntryTransferDirection: String, Codable, Sendable, Equatable {
    case outgoing, incoming
}

/// 用户可修正的候选字段；用于列出显式缺失项。
public enum FinanceEntryCandidateField: String, CaseIterable, Codable, Sendable, Equatable {
    case account, amount, kind, day, purpose
}

/// 确定性规则给出的置信级别；nil 表示字段缺失。
public enum FinanceEntryConfidence: String, Codable, Sendable, Equatable {
    case high, medium, low
}

public struct FinanceEntryFieldConfidence: Equatable, Sendable {
    public var account: FinanceEntryConfidence?
    public var amount: FinanceEntryConfidence?
    public var kind: FinanceEntryConfidence?
    public var day: FinanceEntryConfidence?
    public var purpose: FinanceEntryConfidence?

    public init(account: FinanceEntryConfidence? = nil,
                amount: FinanceEntryConfidence? = nil,
                kind: FinanceEntryConfidence? = nil,
                day: FinanceEntryConfidence? = nil,
                purpose: FinanceEntryConfidence? = nil) {
        self.account = account
        self.amount = amount
        self.kind = kind
        self.day = day
        self.purpose = purpose
    }
}

public struct FinanceTransactionCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: FinanceEntryCandidateSource
    public let rawText: String
    public let createdAt: String
    /// 账户提示；语音输入没有，截图未识别到账户时为 nil。
    public var accountID: String?
    /// 金额绝对值（分）；写入方向由 kind 与 transferDirection 决定。
    public var amountCents: Int64
    public var kind: FinanceEntryCandidateKind
    /// 仅转账使用；nil 表示原话未给出方向，确认前必须补全。
    public var transferDirection: FinanceEntryTransferDirection?
    /// 交易日期；原话没有日期时为 nil，确认前必须补全。
    public var day: String?
    public var purpose: String?
    public var note: String?
    public var confidence: FinanceEntryFieldConfidence

    public init(id: String = UUID().uuidString.lowercased(),
                source: FinanceEntryCandidateSource,
                rawText: String,
                createdAt: String,
                accountID: String? = nil,
                amountCents: Int64,
                kind: FinanceEntryCandidateKind,
                transferDirection: FinanceEntryTransferDirection? = nil,
                day: String? = nil,
                purpose: String? = nil,
                note: String? = nil,
                confidence: FinanceEntryFieldConfidence = FinanceEntryFieldConfidence()) {
        self.id = id
        self.source = source
        self.rawText = rawText
        self.createdAt = createdAt
        self.accountID = accountID
        self.amountCents = amountCents
        self.kind = kind
        self.transferDirection = transferDirection
        self.day = day
        self.purpose = purpose
        self.note = note
        self.confidence = confidence
    }

    /// 金额与类型由候选构造保证存在；账户对交易候选可空，仍列为缺失供视图展示。
    public var missingFields: [FinanceEntryCandidateField] {
        var fields: [FinanceEntryCandidateField] = []
        if accountID == nil { fields.append(.account) }
        if day == nil { fields.append(.day) }
        if purpose == nil { fields.append(.purpose) }
        return fields
    }

    /// 工资、房租和订阅走 F06 周期款项，不写普通交易；按用户可修正的用途判断。
    public var recurringKindHint: FinanceRecurringEventKind? {
        FinanceEntryCandidates.recurringKind(for: purpose)
    }
}

public struct FinanceBalanceCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: FinanceEntryCandidateSource
    public let rawText: String
    public let createdAt: String
    /// 识别并匹配到的账户；识别不到时为 nil，确认前必须补全。
    public var accountID: String?
    /// OCR 读到的账户文字，供用户选择账户或新建账户。
    public var accountHint: String?
    /// 余额按原文符号保存；负债账户在净资产里按绝对值计入。
    public var amountCents: Int64
    public var day: String?
    public var confidence: FinanceEntryFieldConfidence

    public init(id: String = UUID().uuidString.lowercased(),
                source: FinanceEntryCandidateSource,
                rawText: String,
                createdAt: String,
                accountID: String? = nil,
                accountHint: String? = nil,
                amountCents: Int64,
                day: String? = nil,
                confidence: FinanceEntryFieldConfidence = FinanceEntryFieldConfidence()) {
        self.id = id
        self.source = source
        self.rawText = rawText
        self.createdAt = createdAt
        self.accountID = accountID
        self.accountHint = accountHint
        self.amountCents = amountCents
        self.day = day
        self.confidence = confidence
    }

    /// 余额截图必须先确认账户与日期，缺失时保持 nil，不填默认值。
    public var missingFields: [FinanceEntryCandidateField] {
        var fields: [FinanceEntryCandidateField] = []
        if accountID == nil { fields.append(.account) }
        if day == nil { fields.append(.day) }
        return fields
    }
}

public enum FinanceEntryCandidate: Identifiable, Equatable, Sendable {
    case transaction(FinanceTransactionCandidate)
    case balance(FinanceBalanceCandidate)

    public var id: String {
        switch self {
        case .transaction(let candidate): return candidate.id
        case .balance(let candidate): return candidate.id
        }
    }

    public var source: FinanceEntryCandidateSource {
        switch self {
        case .transaction(let candidate): return candidate.source
        case .balance(let candidate): return candidate.source
        }
    }

    public var rawText: String {
        switch self {
        case .transaction(let candidate): return candidate.rawText
        case .balance(let candidate): return candidate.rawText
        }
    }

    public var missingFields: [FinanceEntryCandidateField] {
        switch self {
        case .transaction(let candidate): return candidate.missingFields
        case .balance(let candidate): return candidate.missingFields
        }
    }
}

public enum FinanceEntryScreenshotKind: String, Codable, Sendable, Equatable {
    case balance, transaction
}

public enum FinanceEntryParseIssue: Equatable, Sendable {
    case emptyText
    case referenceDayInvalid(String)
    case amountMissing
    case amountAmbiguous([String])
    case amountInvalid(String)
    case kindUndetermined
    case unrecognizedScreenshot

    public var message: String {
        switch self {
        case .emptyText:
            return "没有可解析的文字"
        case .referenceDayInvalid(let day):
            return "参考日期不合法（\(day)）"
        case .amountMissing:
            return "没有识别到金额"
        case .amountAmbiguous(let tokens):
            return "识别到多个金额（\(tokens.joined(separator: "、"))），需要用户确认"
        case .amountInvalid(let token):
            return "金额无法读取（\(token)）"
        case .kindUndetermined:
            return "无法判断这笔是支出、收入还是转账"
        case .unrecognizedScreenshot:
            return "没有识别到余额或消费记录"
        }
    }
}

public struct FinanceEntryParseFailure: Equatable, Sendable {
    public let source: FinanceEntryCandidateSource
    public let rawText: String
    public let issues: [FinanceEntryParseIssue]
}

public enum FinanceEntryParseOutcome: Equatable, Sendable {
    case candidate(FinanceEntryCandidate)
    case failure(FinanceEntryParseFailure)
}

public enum FinanceEntryConfirmation: Equatable, Sendable {
    case createdTransaction(transactionID: String)
    /// 命中同日同额同向的既有账单：只补备注（可回溯），不生成第二条交易。
    case mergedTransaction(transactionID: String, noteEditID: String?)
    case balanceRecorded(accountID: String, observationID: String)
    /// 工资、房租、订阅只生成周期款项草稿，由 F06 创建，不写普通交易。
    case recurring(FinanceRecurringEventDraft)
}

/// 语音与截图候选的确定性解析。只使用本地文本规则，不调用网络模型。
public enum FinanceEntryCandidates {
    public static func parseVoice(_ text: String,
                                  referenceDay: String,
                                  now: Date = Date(),
                                  id: String = UUID().uuidString.lowercased()) -> FinanceEntryParseOutcome {
        let rawText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty else {
            return .failure(.init(source: .voice, rawText: rawText, issues: [.emptyText]))
        }
        guard let referenceDate = referenceDate(referenceDay) else {
            return .failure(.init(source: .voice, rawText: rawText, issues: [.referenceDayInvalid(referenceDay)]))
        }
        let calendar = Calendar(identifier: .gregorian)
        let day = dayMatch(in: rawText, referenceDate: referenceDate, calendar: calendar)
        let amounts = usableAmountMatches(in: rawText, excluding: day?.range)
        let amount: AmountMatch
        switch selectAmount(amounts.matches, invalidTokens: amounts.invalidTokens) {
        case .selected(let selected):
            amount = selected
        case .missing:
            return .failure(.init(source: .voice, rawText: rawText, issues: [.amountMissing]))
        case .ambiguous(let tokens):
            return .failure(.init(source: .voice, rawText: rawText, issues: [.amountAmbiguous(tokens)]))
        case .invalid(let token):
            return .failure(.init(source: .voice, rawText: rawText, issues: [.amountInvalid(token)]))
        }

        var removalRanges: [Range<String.Index>] = [amount.range]
        if let range = day?.range { removalRanges.append(range) }
        let purpose = voicePurpose(from: rawText, removing: removalRanges)

        let kindInfo: KindMatch
        if let match = kindMatch(in: rawText) {
            kindInfo = match
        } else if let recurring = recurringKind(for: purpose) {
            kindInfo = KindMatch(kind: recurring == .salary ? .income : .expense,
                                 transferDirection: nil, confidence: .medium)
        } else {
            return .failure(.init(source: .voice, rawText: rawText, issues: [.kindUndetermined]))
        }

        let candidate = FinanceTransactionCandidate(
            id: id,
            source: .voice,
            rawText: rawText,
            createdAt: TimestampFormatting.iso.string(from: now),
            accountID: nil,
            amountCents: Int64(amount.cents.magnitude),
            kind: kindInfo.kind,
            transferDirection: kindInfo.transferDirection,
            day: day?.day,
            purpose: purpose,
            note: nil,
            confidence: FinanceEntryFieldConfidence(
                account: nil,
                amount: amount.hasCurrencyMarker ? .high : .medium,
                kind: kindInfo.confidence,
                day: day?.confidence,
                purpose: purpose == nil ? nil : .medium))
        return .candidate(.transaction(candidate))
    }

    public static func parseScreenshot(_ text: String,
                                       kind: FinanceEntryScreenshotKind? = nil,
                                       referenceDay: String,
                                       accounts: [FinanceAccount] = [],
                                       now: Date = Date(),
                                       id: String = UUID().uuidString.lowercased()) -> FinanceEntryParseOutcome {
        let rawText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty else {
            return .failure(.init(source: .screenshot, rawText: rawText, issues: [.emptyText]))
        }
        guard let referenceDate = referenceDate(referenceDay) else {
            return .failure(.init(source: .screenshot, rawText: rawText,
                                  issues: [.referenceDayInvalid(referenceDay)]))
        }
        guard let resolvedKind = kind ?? autoScreenshotKind(rawText) else {
            return .failure(.init(source: .screenshot, rawText: rawText, issues: [.unrecognizedScreenshot]))
        }
        let lines = rawText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let calendar = Calendar(identifier: .gregorian)
        switch resolvedKind {
        case .balance:
            return parseBalanceScreenshot(rawText, lines: lines, referenceDate: referenceDate,
                                          calendar: calendar, accounts: accounts, now: now, id: id)
        case .transaction:
            return parseTransactionScreenshot(rawText, lines: lines, referenceDate: referenceDate,
                                              calendar: calendar, accounts: accounts, now: now, id: id)
        }
    }

    static func recurringKind(for purpose: String?) -> FinanceRecurringEventKind? {
        guard let purpose else { return nil }
        let rules: [(FinanceRecurringEventKind, [String])] = [
            (.salary, ["工资", "薪水", "薪资", "发薪", "salary", "payroll"]),
            (.rent, ["房租", "租金", "租房", "rent"]),
            (.subscription, ["订阅", "会员", "月费", "续费", "subscription"]),
        ]
        for (kind, needles) in rules
        where needles.contains(where: { purpose.range(of: $0, options: .caseInsensitive) != nil }) {
            return kind
        }
        return nil
    }
}

// MARK: - 解析规则

private extension FinanceEntryCandidates {
    struct DayMatch {
        let day: String
        let confidence: FinanceEntryConfidence
        let range: Range<String.Index>
    }

    struct AmountMatch {
        let token: String
        let cents: Int64
        let hasCurrencyMarker: Bool
        let range: Range<String.Index>
    }

    struct KindMatch {
        let kind: FinanceEntryCandidateKind
        let transferDirection: FinanceEntryTransferDirection?
        let confidence: FinanceEntryConfidence
    }

    enum AmountSelection {
        case selected(AmountMatch)
        case missing
        case ambiguous([String])
        case invalid(String)
    }

    static func referenceDate(_ referenceDay: String) -> Date? {
        guard let date = TimestampFormatting.dayDate(referenceDay),
              TimestampFormatting.dayString(date) == referenceDay else { return nil }
        return date
    }

    static func dayMatch(in text: String, referenceDate: Date, calendar: Calendar) -> DayMatch? {
        if let match = firstISODay(in: text) { return match }
        if let match = firstChineseDay(in: text, referenceDate: referenceDate, calendar: calendar) {
            return match
        }
        let relativeDays = [("今天", 0), ("今日", 0), ("昨天", -1), ("昨日", -1), ("前天", -2)]
        var best: (range: Range<String.Index>, offset: Int)?
        for (token, offset) in relativeDays {
            guard let range = text.range(of: token) else { continue }
            if best == nil || range.lowerBound < best!.range.lowerBound {
                best = (range, offset)
            }
        }
        guard let best,
              let shifted = calendar.date(byAdding: .day, value: best.offset, to: referenceDate) else {
            return nil
        }
        return DayMatch(day: TimestampFormatting.dayString(shifted), confidence: .high, range: best.range)
    }

    static func firstISODay(in text: String) -> DayMatch? {
        let pattern = #"([0-9]{4})[./-]([0-9]{1,2})[./-]([0-9]{1,2})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        for result in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let range = Range(result.range, in: text),
                  let year = intGroup(result, 1, in: ns),
                  let month = intGroup(result, 2, in: ns),
                  let day = intGroup(result, 3, in: ns) else { continue }
            let normalized = String(format: "%04d-%02d-%02d", year, month, day)
            guard let date = TimestampFormatting.dayDate(normalized),
                  TimestampFormatting.dayString(date) == normalized else { continue }
            return DayMatch(day: normalized, confidence: .high, range: range)
        }
        return nil
    }

    /// 没有年份的日期晚于参考日时，按最近一次发生回退一年。
    static func firstChineseDay(in text: String, referenceDate: Date, calendar: Calendar) -> DayMatch? {
        let pattern = #"(?:([0-9]{4})年)?([0-9]{1,2})月([0-9]{1,2})[日号]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let referenceYear = calendar.component(.year, from: referenceDate)
        let referenceDayString = TimestampFormatting.dayString(referenceDate)
        for result in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let range = Range(result.range, in: text),
                  let month = intGroup(result, 2, in: ns),
                  let day = intGroup(result, 3, in: ns) else { continue }
            let explicitYear = intGroup(result, 1, in: ns)
            var year = explicitYear ?? referenceYear
            var normalized = String(format: "%04d-%02d-%02d", year, month, day)
            if explicitYear == nil && normalized > referenceDayString {
                year -= 1
                normalized = String(format: "%04d-%02d-%02d", year, month, day)
            }
            guard let date = TimestampFormatting.dayDate(normalized),
                  TimestampFormatting.dayString(date) == normalized else { continue }
            return DayMatch(day: normalized,
                            confidence: explicitYear == nil ? .medium : .high,
                            range: range)
        }
        return nil
    }

    static func intGroup(_ result: NSTextCheckingResult, _ index: Int, in text: NSString) -> Int? {
        let range = result.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return Int(text.substring(with: range))
    }

    static func usableAmountMatches(in text: String,
                                    excluding dayRange: Range<String.Index>?)
        -> (matches: [AmountMatch], invalidTokens: [String]) {
        let pattern = #"(?:[¥￥]\s*)?([-−])?([0-9]+(?:,[0-9]+)*(?:\.[0-9]+)?)(?:\s*(元|块钱|块|人民币|RMB))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return ([], [])
        }
        let ns = text as NSString
        var matches: [AmountMatch] = []
        var invalidTokens: [String] = []
        for result in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let range = Range(result.range, in: text) else { continue }
            if let dayRange, overlaps(range, dayRange) { continue }
            if range.lowerBound > text.startIndex,
               text[text.index(before: range.lowerBound)] == ":" { continue }
            if range.upperBound < text.endIndex, text[range.upperBound] == ":" { continue }
            let token = String(text[range]).trimmingCharacters(in: .whitespaces)
            let numberRange = result.range(at: 2)
            guard numberRange.location != NSNotFound else { continue }
            let number = ns.substring(with: numberRange).replacingOccurrences(of: ",", with: "")
            let negative = result.range(at: 1).location != NSNotFound
            guard let cents = FinanceLedger.cents(from: (negative ? "-" : "") + number), cents != 0 else {
                invalidTokens.append(token)
                continue
            }
            let hasCurrency = token.contains("¥") || token.contains("￥")
                || result.range(at: 3).location != NSNotFound
            matches.append(AmountMatch(token: token, cents: cents,
                                       hasCurrencyMarker: hasCurrency, range: range))
        }
        return (matches, invalidTokens)
    }

    static func selectAmount(_ matches: [AmountMatch], invalidTokens: [String]) -> AmountSelection {
        guard !matches.isEmpty else {
            if let invalid = invalidTokens.first { return .invalid(invalid) }
            return .missing
        }
        let values = Set(matches.map(\.cents))
        if values.count == 1, let first = matches.first {
            return .selected(first)
        }
        let marked = matches.filter(\.hasCurrencyMarker)
        let markedValues = Set(marked.map(\.cents))
        if markedValues.count == 1, let value = markedValues.first,
           let selected = marked.first(where: { $0.cents == value }) {
            return .selected(selected)
        }
        var tokens: [String] = []
        for match in matches where !tokens.contains(match.token) {
            tokens.append(match.token)
        }
        return .ambiguous(tokens)
    }

    static func overlaps(_ left: Range<String.Index>, _ right: Range<String.Index>) -> Bool {
        left.lowerBound < right.upperBound && right.lowerBound < left.upperBound
    }

    static func removing(_ ranges: [Range<String.Index>], from text: String) -> String {
        var result = text
        for range in ranges.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            result.removeSubrange(range)
        }
        return result
    }

    static func voicePurpose(from text: String, removing ranges: [Range<String.Index>]) -> String? {
        var remaining = removing(ranges, from: text)
        let cues = ["转账", "转给", "转出", "转入", "汇款", "汇给", "汇出", "汇入",
                    "收入", "收款", "收到", "入账", "到账", "进账",
                    "花了", "消费", "支付", "付款", "支出", "扣款",
                    "买了", "用了", "付了"]
        for cue in cues {
            remaining = remaining.replacingOccurrences(of: cue, with: " ")
        }
        remaining = remaining.replacingOccurrences(of: "了", with: " ")
        let compact = remaining.split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .joined(separator: " ")
        let trimmed = compact.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        return trimmed.isEmpty ? nil : trimmed
    }

    static func kindMatch(in text: String) -> KindMatch? {
        if let transfer = transferKindMatch(in: text) { return transfer }
        let incomeCues = ["收入", "收款", "收到", "入账", "到账", "进账"]
        if incomeCues.contains(where: { text.contains($0) }) {
            return KindMatch(kind: .income, transferDirection: nil, confidence: .high)
        }
        let expenseCues = ["花了", "消费", "支付", "付款", "支出", "扣款", "买了", "用了", "付了", "买"]
        if expenseCues.contains(where: { text.contains($0) }) {
            return KindMatch(kind: .expense, transferDirection: nil, confidence: .high)
        }
        return nil
    }

    static func transferKindMatch(in text: String) -> KindMatch? {
        let transferCues = ["转账", "转给", "转出", "转入", "汇款", "汇给", "汇出", "汇入"]
        guard transferCues.contains(where: { text.contains($0) }) else { return nil }
        let incoming = text.contains("转入") || text.contains("汇入")
            || (text.contains("收到") && (text.contains("转账") || text.contains("汇款")))
        let outgoing = text.contains("转给") || text.contains("转出") || text.contains("汇给")
            || text.contains("汇出") || text.contains("转账给")
        let direction: FinanceEntryTransferDirection?
        if incoming && !outgoing {
            direction = .incoming
        } else if outgoing && !incoming {
            direction = .outgoing
        } else {
            direction = nil
        }
        return KindMatch(kind: .transfer, transferDirection: direction, confidence: .high)
    }

    static func autoScreenshotKind(_ text: String) -> FinanceEntryScreenshotKind? {
        let hasBalance = text.contains("余额")
        let hasPayment = ["支付", "消费", "付款", "收款", "转账", "退款", "扣款", "实付"]
            .contains { text.contains($0) }
        if hasBalance && !hasPayment { return .balance }
        if hasPayment { return .transaction }
        return nil
    }

    static func matchAccountID(hint: String?, accounts: [FinanceAccount]) -> String? {
        guard let hint else { return nil }
        let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let matches = accounts.filter {
            $0.status == .active && !$0.name.isEmpty
                && trimmed.range(of: $0.name, options: .caseInsensitive) != nil
        }
        guard let longest = matches.map({ $0.name.count }).max() else { return nil }
        let best = matches.filter { $0.name.count == longest }
        return best.count == 1 ? best[0].id : nil
    }

    static func isDateLike(_ text: String) -> Bool {
        guard text.contains(where: { $0.isNumber }) else { return false }
        return text.contains("-") || text.contains("/") || text.contains(":")
            || text.contains("月") || text.contains("日")
    }

    static func parseBalanceScreenshot(_ text: String, lines: [String], referenceDate: Date,
                                       calendar: Calendar, accounts: [FinanceAccount],
                                       now: Date, id: String) -> FinanceEntryParseOutcome {
        let day = dayMatch(in: text, referenceDate: referenceDate, calendar: calendar)
        var found: [(match: AmountMatch, line: String, lineIndex: Int, onLine: Bool)] = []
        var invalidTokens: [String] = []
        for (index, line) in lines.enumerated() {
            guard line.range(of: "余额") != nil else { continue }
            let lineDay = dayMatch(in: line, referenceDate: referenceDate, calendar: calendar)
            let lineAmounts = usableAmountMatches(in: line, excluding: lineDay?.range)
            invalidTokens.append(contentsOf: lineAmounts.invalidTokens)
            found.append(contentsOf: lineAmounts.matches.map {
                (match: $0, line: line, lineIndex: index, onLine: true)
            })
            if lineAmounts.matches.isEmpty, index + 1 < lines.count {
                let next = lines[index + 1]
                let nextDay = dayMatch(in: next, referenceDate: referenceDate, calendar: calendar)
                let nextAmounts = usableAmountMatches(in: next, excluding: nextDay?.range)
                invalidTokens.append(contentsOf: nextAmounts.invalidTokens)
                found.append(contentsOf: nextAmounts.matches.map {
                    (match: $0, line: line, lineIndex: index, onLine: false)
                })
            }
        }
        guard !found.isEmpty else {
            let issues: [FinanceEntryParseIssue] = invalidTokens.isEmpty
                ? [.amountMissing] : [.amountInvalid(invalidTokens[0])]
            return .failure(.init(source: .screenshot, rawText: text, issues: issues))
        }
        let values = Set(found.map { $0.match.cents })
        guard values.count == 1, let chosen = found.first else {
            return .failure(.init(source: .screenshot, rawText: text,
                                  issues: [.amountAmbiguous(found.map { $0.match.token })]))
        }
        let hint = balanceAccountHint(line: chosen.line,
                                      amount: chosen.onLine ? chosen.match : nil,
                                      lines: lines,
                                      lineIndex: chosen.lineIndex)
        let accountID = matchAccountID(hint: hint, accounts: accounts)
        let confidence = FinanceEntryFieldConfidence(
            account: accountID == nil ? nil : .high,
            amount: chosen.match.hasCurrencyMarker ? .high : .medium,
            kind: nil,
            day: day?.confidence,
            purpose: nil)
        let candidate = FinanceBalanceCandidate(
            id: id,
            source: .screenshot,
            rawText: text,
            createdAt: TimestampFormatting.iso.string(from: now),
            accountID: accountID,
            accountHint: hint,
            amountCents: chosen.match.cents,
            day: day?.day,
            confidence: confidence)
        return .candidate(.balance(candidate))
    }

    static func balanceAccountHint(line: String, amount: AmountMatch?, lines: [String],
                                   lineIndex: Int) -> String? {
        var hint = line
        if let amount {
            hint.removeSubrange(amount.range)
        }
        for label in ["可用余额", "账户余额", "当前余额", "余额"] {
            if let range = hint.range(of: label) {
                hint.removeSubrange(range)
            }
        }
        for generic in ["可用", "账户", "当前", "人民币", "¥", "￥"] {
            hint = hint.replacingOccurrences(of: generic, with: "")
        }
        hint = hint.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        if !hint.isEmpty { return hint }
        guard lineIndex > 0 else { return nil }
        let previous = lines[lineIndex - 1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !previous.isEmpty,
              previous.range(of: "余额") == nil,
              !isDateLike(previous),
              !previous.contains("¥"),
              !previous.contains("￥") else { return nil }
        return previous
    }

    static func parseTransactionScreenshot(_ text: String, lines: [String], referenceDate: Date,
                                           calendar: Calendar, accounts: [FinanceAccount],
                                           now: Date, id: String) -> FinanceEntryParseOutcome {
        let day = dayMatch(in: text, referenceDate: referenceDate, calendar: calendar)
        var amountMatches: [AmountMatch] = []
        var invalidTokens: [String] = []
        let tiers = [
            ["实付", "金额", "合计"],
            ["支付", "消费", "收款", "退款", "扣款", "付款"],
        ]
        for tier in tiers {
            for line in lines where tier.contains(where: { line.contains($0) }) {
                let lineDay = dayMatch(in: line, referenceDate: referenceDate, calendar: calendar)
                let result = usableAmountMatches(in: line, excluding: lineDay?.range)
                amountMatches.append(contentsOf: result.matches)
                invalidTokens.append(contentsOf: result.invalidTokens)
            }
            if !amountMatches.isEmpty { break }
        }
        if amountMatches.isEmpty {
            for line in lines {
                let lineDay = dayMatch(in: line, referenceDate: referenceDate, calendar: calendar)
                let result = usableAmountMatches(in: line, excluding: lineDay?.range)
                amountMatches.append(contentsOf: result.matches)
                invalidTokens.append(contentsOf: result.invalidTokens)
            }
        }
        let amount: AmountMatch
        switch selectAmount(amountMatches, invalidTokens: invalidTokens) {
        case .selected(let selected):
            amount = selected
        case .missing:
            return .failure(.init(source: .screenshot, rawText: text, issues: [.amountMissing]))
        case .ambiguous(let tokens):
            return .failure(.init(source: .screenshot, rawText: text, issues: [.amountAmbiguous(tokens)]))
        case .invalid(let token):
            return .failure(.init(source: .screenshot, rawText: text, issues: [.amountInvalid(token)]))
        }

        let purpose = screenshotPurpose(lines: lines)
        let kindInfo: KindMatch
        if let match = kindMatch(in: text) {
            kindInfo = match
        } else if let recurring = recurringKind(for: purpose?.value) {
            kindInfo = KindMatch(kind: recurring == .salary ? .income : .expense,
                                 transferDirection: nil, confidence: .medium)
        } else {
            return .failure(.init(source: .screenshot, rawText: text, issues: [.kindUndetermined]))
        }
        let magnitude = Int64(amount.cents.magnitude)
        guard magnitude > 0 else {
            return .failure(.init(source: .screenshot, rawText: text,
                                  issues: [.amountInvalid(amount.token)]))
        }
        let accountID = matchAccountID(hint: text, accounts: accounts)
        let confidence = FinanceEntryFieldConfidence(
            account: accountID == nil ? nil : .high,
            amount: amount.hasCurrencyMarker ? .high : .medium,
            kind: kindInfo.confidence,
            day: day?.confidence,
            purpose: purpose?.confidence)
        let candidate = FinanceTransactionCandidate(
            id: id,
            source: .screenshot,
            rawText: text,
            createdAt: TimestampFormatting.iso.string(from: now),
            accountID: accountID,
            amountCents: magnitude,
            kind: kindInfo.kind,
            transferDirection: kindInfo.transferDirection,
            day: day?.day,
            purpose: purpose?.value,
            note: nil,
            confidence: confidence)
        return .candidate(.transaction(candidate))
    }

    static func screenshotPurpose(lines: [String])
        -> (value: String, confidence: FinanceEntryConfidence)? {
        let labels = ["商户", "收款方", "商品", "说明", "交易对方", "对方"]
        for line in lines {
            for label in labels {
                for separator in ["：", ":"] {
                    let prefix = label + separator
                    guard line.hasPrefix(prefix) else { continue }
                    let value = String(line.dropFirst(prefix.count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty { return (value, .high) }
                }
            }
        }
        let headers = ["支付成功", "交易成功", "付款成功", "收款成功", "账单详情", "交易详情", "明细"]
        for line in lines {
            guard !line.isEmpty,
                  !line.contains("余额"),
                  !line.contains(where: { $0.isNumber }),
                  !headers.contains(line) else { continue }
            return (line, .medium)
        }
        return nil
    }
}

// MARK: - 确认写入

extension VoiceOSStore {
    /// 确认后才写账本；命中同日同额同向的既有交易时只补备注。
    @discardableResult
    public func confirmFinanceEntryCandidate(_ candidate: FinanceEntryCandidate) throws -> FinanceEntryConfirmation {
        switch candidate {
        case .transaction(let transaction):
            return try confirmFinanceTransactionCandidate(transaction)
        case .balance(let balance):
            return try confirmFinanceBalanceCandidate(balance)
        }
    }

    private func confirmFinanceTransactionCandidate(_ candidate: FinanceTransactionCandidate) throws -> FinanceEntryConfirmation {
        guard candidate.amountCents > 0 else { throw VoiceOSError("补录金额必须为正整数分") }
        guard let day = candidate.day else { throw VoiceOSError("请先确认交易日期") }
        guard let dayDate = TimestampFormatting.dayDate(day),
              TimestampFormatting.dayString(dayDate) == day else {
            throw VoiceOSError("交易日期不合法（应为 YYYY-MM-DD）")
        }
        if candidate.kind == .transfer {
            guard candidate.transferDirection != nil else { throw VoiceOSError("请先确认转账方向") }
        } else if candidate.transferDirection != nil {
            throw VoiceOSError("只有转账候选需要方向")
        }
        let recurringKind = candidate.recurringKindHint
        var accountCurrency: String?
        if let accountID = candidate.accountID {
            guard let row = try db.query("SELECT status,currency FROM finance_accounts WHERE id=?",
                                         [accountID]).first else {
                throw VoiceOSError("账户不存在")
            }
            accountCurrency = row["currency"]
            if row["status"] != FinanceAccountStatus.active.rawValue {
                throw VoiceOSError("账户已归档，不能记账")
            }
        }
        if let recurringKind {
            let draft = FinanceRecurringEventDraft(
                name: financeEntryText(candidate.purpose) ?? financeEntryRecurringName(recurringKind),
                kind: recurringKind,
                direction: recurringKind == .salary ? .income : .expense,
                amountCents: candidate.amountCents,
                currency: accountCurrency ?? "CNY",
                dayOfMonth: Calendar(identifier: .gregorian).component(.day, from: dayDate),
                startDay: day,
                accountID: candidate.accountID,
                source: .manual)
            return .recurring(draft)
        }
        if let accountCurrency, accountCurrency != FinanceLedger.currency {
            throw VoiceOSError("流水只支持人民币账户")
        }
        let signedAmount = financeEntrySignedAmount(candidate)
        let transactionID = "\(candidate.source.rawValue):\(candidate.id)"
        let category = financeEntryText(candidate.purpose) ?? "未分类"
        let detail = financeEntryText(candidate.note)
        // 同一候选重试先按自己的落库标识返回，避免把自己的记录当成既有账单汇合。
        if let row = try db.query("""
        SELECT day,kind,amount_cents,category,detail,payment_account FROM finance_transactions WHERE transaction_id=?
        """, [transactionID]).first {
            guard row["payment_account"] == candidate.accountID, row["day"] == day,
                  row["kind"] == candidate.kind.rawValue,
                  Int64(row["amount_cents"] ?? "") == signedAmount,
                  row["category"] == category,
                  row["detail"] == detail else {
                throw VoiceOSError("候选标识已写入另一笔交易，请重新生成候选")
            }
            return .createdTransaction(transactionID: transactionID)
        }
        let month = String(day.prefix(7))
        let matches = try financeTransactions(inMonth: month).filter {
            candidate.accountID == nil && $0.day == day
                && $0.amountCents.magnitude == candidate.amountCents.magnitude
                && financeEntryMatches($0, kind: candidate.kind,
                                       direction: candidate.transferDirection)
        }
        if matches.count > 1 {
            throw VoiceOSError("同一天有多笔同额同向交易，无法确定合并目标")
        }
        if let existing = matches.first {
            let supplement = financeEntryText(candidate.note) ?? financeEntryText(candidate.purpose)
            guard let supplement else {
                return .mergedTransaction(transactionID: existing.transactionID, noteEditID: nil)
            }
            let existingNote = financeEntryText(existing.detail)
            if let existingNote,
               existingNote.split(separator: "；").map(String.init).contains(supplement) {
                return .mergedTransaction(transactionID: existing.transactionID, noteEditID: nil)
            }
            let merged = [existingNote, supplement].compactMap { $0 }.joined(separator: "；")
            let edit = try setFinanceTransactionNote(transactionID: existing.transactionID, note: merged)
            return .mergedTransaction(transactionID: existing.transactionID, noteEditID: edit?.id)
        }
        let values: [String?] = [
            transactionID, day, candidate.kind.rawValue, String(signedAmount), category,
            TimestampFormatting.iso.string(from: Date()), nil, detail,
            FinanceTransactionChannel.manual.rawValue,
        ]
        let transaction = FinanceTransaction(transactionID: transactionID, day: day,
            kind: FinanceTransactionKind(rawValue: candidate.kind.rawValue)!, amountCents: signedAmount,
            category: category, detail: detail)
        let pairs = try financePairSuggestions(newRows: [transaction], newChannel: .manual, windowDays: 0)
        try db.transaction {
            try db.execute("""
            INSERT INTO finance_transactions(transaction_id,day,kind,amount_cents,category,imported_at,
              original_transaction_id,detail,channel,payment_account,occurred_at)
            VALUES(?,?,?,?,?,?,?,?,?,?,?)
            """, values + [candidate.accountID, candidate.createdAt])
            try financeInsertPairSuggestions(pairs, createdAt: candidate.createdAt)
        }
        return .createdTransaction(transactionID: transactionID)
    }

    private func confirmFinanceBalanceCandidate(_ candidate: FinanceBalanceCandidate) throws -> FinanceEntryConfirmation {
        let missing = candidate.missingFields
        guard missing.isEmpty else {
            throw VoiceOSError("余额截图还需要确认："
                + missing.map { financeEntryFieldLabel($0) }.joined(separator: "、"))
        }
        guard let accountID = candidate.accountID, let day = candidate.day else {
            throw VoiceOSError("余额截图还需要确认账户与日期")
        }
        let observation = try recordFinanceBalanceObservation(accountID: accountID, day: day,
                                                              amountCents: candidate.amountCents,
                                                              source: .imported)
        return .balanceRecorded(accountID: observation.accountID, observationID: observation.id)
    }

    private func financeEntrySignedAmount(_ candidate: FinanceTransactionCandidate) -> Int64 {
        switch candidate.kind {
        case .expense:
            return -candidate.amountCents
        case .income:
            return candidate.amountCents
        case .transfer:
            return candidate.transferDirection == .incoming ? candidate.amountCents : -candidate.amountCents
        }
    }

    private func financeEntryMatches(_ transaction: FinanceTransaction,
                                     kind: FinanceEntryCandidateKind,
                                     direction: FinanceEntryTransferDirection?) -> Bool {
        switch kind {
        case .expense:
            return transaction.kind == .expense && transaction.amountCents < 0
        case .income:
            return transaction.kind == .income && transaction.amountCents > 0
        case .transfer:
            guard transaction.kind == .transfer else { return false }
            switch direction {
            case .outgoing: return transaction.amountCents < 0
            case .incoming: return transaction.amountCents > 0
            case nil: return false
            }
        }
    }

    private func financeEntryText(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func financeEntryRecurringName(_ kind: FinanceRecurringEventKind) -> String {
        switch kind {
        case .salary: return "工资"
        case .rent: return "房租"
        case .subscription: return "订阅"
        case .repayment: return "还款"
        case .other: return "款项"
        }
    }

    private func financeEntryFieldLabel(_ field: FinanceEntryCandidateField) -> String {
        switch field {
        case .account: return "账户"
        case .amount: return "金额"
        case .kind: return "类型"
        case .day: return "日期"
        case .purpose: return "用途"
        }
    }
}