import Foundation

/// 投资绩效的现金流与估值形状。金额一律整数分；现金流以投资者视角带符号，
/// 投入为负、收回为正，估值日组合价值作为终值正流参与 XIRR。
public struct FinancePerformanceFlow: Equatable, Sendable {
    public let day: String
    public let amountCents: Int64

    public init(day: String, amountCents: Int64) {
        self.day = day
        self.amountCents = amountCents
    }
}

public struct FinancePerformanceValuation: Equatable, Sendable {
    public let day: String
    public let valueCents: Int64

    public init(day: String, valueCents: Int64) {
        self.day = day
        self.valueCents = valueCents
    }
}

/// XIRR 保持未计算的结构化原因。无可用解或资料不足时不抛零、不返回 0%。
public enum FinanceXIRRGap: Equatable, Sendable {
    /// 缺估值日终值：没有终值流就没有可解方程。
    case missingTerminalValuation
    case invalidFlowDay(String)
    /// 估值日早于某笔外部现金流，该估值不再是终值。
    case valuationBeforeFlows(day: String)
    /// 全部现金流落在同一天，跨期为 0，年化无定义。
    case insufficientSpan
    /// 现金流未同时出现负流与正流，折现方程没有符号变化。
    case noSignChange
    /// 数值区间内找不到根。
    case noRootInRange
    /// 求根过程未能收敛。
    case convergenceFailed
}

public struct FinanceXIRRInput: Equatable, Sendable {
    /// 外部现金流，负为投入、正为收回；账户内买卖、留存分红与费用不越过账户边界。
    public let flows: [FinancePerformanceFlow]
    /// 估值日组合价值；nil 表示资料不足。
    public let terminal: FinancePerformanceValuation?

    public init(flows: [FinancePerformanceFlow], terminal: FinancePerformanceValuation?) {
        self.flows = flows
        self.terminal = terminal
    }
}

public struct FinanceXIRRResult: Equatable, Sendable {
    /// 年化收益率，小数（0.0541667 即 5.4167%）；未计算时为 nil。
    public let annualizedRate: Decimal?
    /// 年化收益率万分比，四舍五入（half away from zero）。
    public let annualizedBps: Int?
    /// 方程使用的现金流笔数，含估值日终值。
    public let flowCount: Int
    public let externalFlowCount: Int
    /// 首笔现金流日到估值日的自然日数。
    public let spanDays: Int?
    public let firstFlowDay: String?
    public let valuationDay: String?
    /// 网格扫描发现多于一个符号变化区间时标记；结果仍取最接近 0 的根。
    public let multipleRootsFound: Bool
    public let gaps: [FinanceXIRRGap]

    public static let conventionText = "Actual/365：以首笔现金流日为折现起点，年化率 r 满足 Σ 现金流 ÷ (1+r)^(天数/365) = 0，一年按 365 个自然日"

    /// 年化口径说明，随结果展示。
    public var convention: String { Self.conventionText }

    public init(annualizedRate: Decimal?, annualizedBps: Int?, flowCount: Int,
                externalFlowCount: Int, spanDays: Int?, firstFlowDay: String?,
                valuationDay: String?, multipleRootsFound: Bool, gaps: [FinanceXIRRGap]) {
        self.annualizedRate = annualizedRate
        self.annualizedBps = annualizedBps
        self.flowCount = flowCount
        self.externalFlowCount = externalFlowCount
        self.spanDays = spanDays
        self.firstFlowDay = firstFlowDay
        self.valuationDay = valuationDay
        self.multipleRootsFound = multipleRootsFound
        self.gaps = gaps
    }
}

public struct FinanceTWRPeriod: Equatable, Sendable {
    /// 子期结束日；子期起点为上一子期结束日，首期起点为输入的开端日。
    public let endDay: String
    /// 期末组合估值；nil 表示该子期缺估值。
    public let endValueCents: Int64?

    public init(endDay: String, endValueCents: Int64?) {
        self.endDay = endDay
        self.endValueCents = endValueCents
    }
}

public struct FinanceTWRInput: Equatable, Sendable {
    public let openingDay: String
    public let openingValueCents: Int64?
    /// 相邻子期按结束日串联；链式结构让「不连续的子期」不可表示。
    public let periods: [FinanceTWRPeriod]
    /// 带日期的外部现金流；区间 (起点, 端点] 内的净额按区间起点口径计入。
    public let flows: [FinancePerformanceFlow]

    public init(openingDay: String, openingValueCents: Int64?,
                periods: [FinanceTWRPeriod], flows: [FinancePerformanceFlow]) {
        self.openingDay = openingDay
        self.openingValueCents = openingValueCents
        self.periods = periods
        self.flows = flows
    }
}

public enum FinanceTimeWeightedGap: Equatable, Sendable {
    case missingOpeningValuation
    case missingSubPeriodValuation(startDay: String, endDay: String)
    case invalidPeriod(startDay: String, endDay: String)
    /// 期初估值加净外部现金流不为正，区间收益率无定义。
    case nonPositiveBasis(startDay: String, endDay: String)
    case invalidFlowDay(String)
    /// 落在所有子期之外的现金流，披露但不参与计算。
    case flowsOutsidePeriods(days: [String])
    case insufficientSpan
}

public struct FinanceTimeWeightedSubPeriod: Equatable, Sendable {
    public let startDay: String
    public let endDay: String
    public let startValueCents: Int64
    public let endValueCents: Int64
    /// 区间净外部现金流，流入为正、流出为负。
    public let netExternalFlowCents: Int64
    /// 区间净值收益率 = 期末 ÷ (期初 + 净外部现金流) − 1。
    public let returnRate: Decimal

    public init(startDay: String, endDay: String, startValueCents: Int64,
                endValueCents: Int64, netExternalFlowCents: Int64, returnRate: Decimal) {
        self.startDay = startDay
        self.endDay = endDay
        self.startValueCents = startValueCents
        self.endValueCents = endValueCents
        self.netExternalFlowCents = netExternalFlowCents
        self.returnRate = returnRate
    }
}

public struct FinanceTimeWeightedResult: Equatable, Sendable {
    /// 子期明细；未计算时为空。
    public let subPeriods: [FinanceTimeWeightedSubPeriod]
    public let cumulativeReturn: Decimal?
    public let annualizedReturn: Decimal?
    public let periodCount: Int
    public let spanDays: Int?
    public let gaps: [FinanceTimeWeightedGap]

    public static let conventionText = "子期收益 = 期末估值 ÷ (期初估值 + 区间净外部现金流) − 1（外部现金流按区间起点口径）；累计收益为子期收益连乘，年化按 Actual/365"

    /// 区间与年化口径说明，随结果展示。
    public var convention: String { Self.conventionText }

    public init(subPeriods: [FinanceTimeWeightedSubPeriod], cumulativeReturn: Decimal?,
                annualizedReturn: Decimal?, periodCount: Int, spanDays: Int?,
                gaps: [FinanceTimeWeightedGap]) {
        self.subPeriods = subPeriods
        self.cumulativeReturn = cumulativeReturn
        self.annualizedReturn = annualizedReturn
        self.periodCount = periodCount
        self.spanDays = spanDays
        self.gaps = gaps
    }
}

public enum FinancePerformance {
    /// 把 F07 的投资活动映射为 XIRR 外部现金流：externalIn 为负（投入），
    /// externalOut 为正（收回）；buy/sell 是账户内互换，留存分红与费用已包含在
    /// 组合价值里，都不进入外部现金流。
    public static func externalFlows(activities: [FinanceInvestmentActivity],
                                     accountID: String? = nil) -> [FinancePerformanceFlow] {
        activities
            .filter { accountID == nil || $0.accountID == accountID }
            .compactMap { activity -> FinancePerformanceFlow? in
                switch activity.kind {
                case .externalIn:
                    return FinancePerformanceFlow(day: activity.day, amountCents: -activity.amountCents)
                case .externalOut:
                    return FinancePerformanceFlow(day: activity.day, amountCents: activity.amountCents)
                case .buy, .sell, .dividend, .fee:
                    return nil
                }
            }
            .sorted { lhs, rhs in
                lhs.day == rhs.day ? lhs.amountCents < rhs.amountCents : lhs.day < rhs.day
            }
    }

    /// 求年化率 r，使 Σ 现金流 ÷ (1+r)^(天数/365) = 0。先以 0.1 为种子做 Newton，
    /// 失败或落在其他区间时回退到网格扫描定位符号变化区间再二分；网格在对数尺度上
    /// 覆盖 1+r ∈ [1e-4, 1e4]。多个根时取最接近 0 的根并标记。
    public static func xirr(_ input: FinanceXIRRInput) -> FinanceXIRRResult {
        let externalFlows = input.flows.sorted { lhs, rhs in
            lhs.day == rhs.day ? lhs.amountCents < rhs.amountCents : lhs.day < rhs.day
        }
        let externalCount = externalFlows.count
        guard let terminal = input.terminal else {
            return xirrResult(rate: nil, externalCount: externalCount, hasTerminal: false,
                              spanDays: nil, firstDay: nil, valuationDay: nil,
                              multipleRoots: false, gaps: [.missingTerminalValuation])
        }
        var gaps: [FinanceXIRRGap] = []
        var points: [(day: String, date: Date, amountCents: Int64)] = []
        for flow in externalFlows {
            guard let date = performanceDayDate(flow.day) else {
                gaps.append(.invalidFlowDay(flow.day))
                continue
            }
            points.append((flow.day, date, flow.amountCents))
        }
        guard let terminalDate = performanceDayDate(terminal.day) else {
            gaps.append(.invalidFlowDay(terminal.day))
            return xirrResult(rate: nil, externalCount: externalCount, hasTerminal: true,
                              spanDays: nil, firstDay: points.map(\.day).min(),
                              valuationDay: terminal.day, multipleRoots: false, gaps: gaps)
        }
        guard gaps.isEmpty else {
            return xirrResult(rate: nil, externalCount: externalCount, hasTerminal: true,
                              spanDays: nil, firstDay: points.map(\.day).min(),
                              valuationDay: terminal.day, multipleRoots: false, gaps: gaps)
        }
        points.append((terminal.day, terminalDate, terminal.valueCents))
        if let offending = points.filter({ $0.date > terminalDate }).map(\.day).max() {
            gaps.append(.valuationBeforeFlows(day: offending))
        }
        let firstDate = points.map(\.date).min() ?? terminalDate
        let firstDay = points.map(\.day).min() ?? terminal.day
        let spanDays = performanceDayDistance(from: firstDate, to: terminalDate)
        if spanDays <= 0 {
            gaps.append(.insufficientSpan)
        }
        let hasNegative = points.contains { $0.amountCents < 0 }
        let hasPositive = points.contains { $0.amountCents > 0 }
        if !hasNegative || !hasPositive {
            gaps.append(.noSignChange)
        }
        guard gaps.isEmpty else {
            return xirrResult(rate: nil, externalCount: externalCount, hasTerminal: true,
                              spanDays: spanDays, firstDay: firstDay,
                              valuationDay: terminal.day, multipleRoots: false, gaps: gaps)
        }
        let terms = points.map { point in
            XIRRTerm(years: Double(performanceDayDistance(from: firstDate, to: point.date)) / 365.0,
                     amountCents: Double(point.amountCents))
        }
        switch searchRoot(terms: terms) {
        case .found(let rate, let multipleRoots):
            let decimalRate = decimalRate(from: rate)
            return xirrResult(rate: decimalRate, bps: bps(rate: decimalRate),
                              externalCount: externalCount, hasTerminal: true,
                              spanDays: spanDays, firstDay: firstDay,
                              valuationDay: terminal.day, multipleRoots: multipleRoots, gaps: [])
        case .noRoot:
            return xirrResult(rate: nil, externalCount: externalCount, hasTerminal: true,
                              spanDays: spanDays, firstDay: firstDay,
                              valuationDay: terminal.day, multipleRoots: false, gaps: [.noRootInRange])
        case .convergenceFailed:
            return xirrResult(rate: nil, externalCount: externalCount, hasTerminal: true,
                              spanDays: spanDays, firstDay: firstDay,
                              valuationDay: terminal.day, multipleRoots: false,
                              gaps: [.convergenceFailed])
        }
    }

    /// 时间加权收益：相邻子期估值齐全时，区间收益按「外部现金流计在区间起点」的
    /// 口径连乘；任一子期缺估值、链不连续或期初基数不为正时整体保持未计算。
    public static func timeWeighted(_ input: FinanceTWRInput) -> FinanceTimeWeightedResult {
        var gaps: [FinanceTimeWeightedGap] = []
        func uncomputed(spanDays: Int?) -> FinanceTimeWeightedResult {
            FinanceTimeWeightedResult(subPeriods: [], cumulativeReturn: nil, annualizedReturn: nil,
                                      periodCount: input.periods.count, spanDays: spanDays,
                                      gaps: gaps)
        }
        guard let openingValue = input.openingValueCents else {
            gaps.append(.missingOpeningValuation)
            return uncomputed(spanDays: nil)
        }
        guard let openingDate = performanceDayDate(input.openingDay) else {
            gaps.append(.invalidPeriod(startDay: input.openingDay, endDay: input.openingDay))
            return uncomputed(spanDays: nil)
        }
        var blocked = false
        for flow in input.flows where performanceDayDate(flow.day) == nil {
            gaps.append(.invalidFlowDay(flow.day))
            blocked = true
        }

        var previousDay = input.openingDay
        var previousDate = openingDate
        var previousValue: Int64? = openingValue
        var subPeriods: [FinanceTimeWeightedSubPeriod] = []
        var intervals: [(start: String, end: String)] = []
        var lastDate = openingDate
        for period in input.periods {
            guard let endDate = performanceDayDate(period.endDay), endDate > previousDate else {
                gaps.append(.invalidPeriod(startDay: previousDay, endDay: period.endDay))
                return uncomputed(spanDays: performanceDayDistance(from: openingDate, to: lastDate))
            }
            intervals.append((previousDay, period.endDay))
            if let endValue = period.endValueCents {
                if let startValue = previousValue {
                    let netFlow = input.flows.reduce(Int64(0)) { sum, flow in
                        guard flow.day > previousDay, flow.day <= period.endDay else { return sum }
                        return sum + flow.amountCents
                    }
                    let basis = startValue + netFlow
                    if basis > 0 {
                        subPeriods.append(FinanceTimeWeightedSubPeriod(
                            startDay: previousDay, endDay: period.endDay,
                            startValueCents: startValue, endValueCents: endValue,
                            netExternalFlowCents: netFlow,
                            returnRate: Decimal(endValue) / Decimal(basis) - 1))
                    } else {
                        gaps.append(.nonPositiveBasis(startDay: previousDay, endDay: period.endDay))
                        blocked = true
                    }
                }
            } else {
                gaps.append(.missingSubPeriodValuation(startDay: previousDay, endDay: period.endDay))
                blocked = true
            }
            previousDay = period.endDay
            previousDate = endDate
            previousValue = period.endValueCents
            lastDate = endDate
        }
        guard !input.periods.isEmpty else {
            gaps.append(.insufficientSpan)
            return uncomputed(spanDays: nil)
        }
        let spanDays = performanceDayDistance(from: openingDate, to: lastDate)
        var outsideDays: [String] = []
        for flow in input.flows where performanceDayDate(flow.day) != nil {
            let inside = intervals.contains { flow.day > $0.start && flow.day <= $0.end }
            if !inside { outsideDays.append(flow.day) }
        }
        if !outsideDays.isEmpty {
            gaps.append(.flowsOutsidePeriods(days: Array(Set(outsideDays)).sorted()))
        }
        guard !blocked else {
            return uncomputed(spanDays: spanDays)
        }
        guard spanDays > 0 else {
            gaps.append(.insufficientSpan)
            return uncomputed(spanDays: spanDays)
        }
        let factor = subPeriods.reduce(Decimal(1)) { $0 * (1 + $1.returnRate) }
        let cumulative = factor - 1
        let annualized: Decimal? = {
            let base = NSDecimalNumber(decimal: factor).doubleValue
            guard base > 0 else { return nil }
            return decimalRate(from: pow(base, 365.0 / Double(spanDays)) - 1)
        }()
        return FinanceTimeWeightedResult(subPeriods: subPeriods, cumulativeReturn: cumulative,
                                         annualizedReturn: annualized, periodCount: input.periods.count,
                                         spanDays: spanDays, gaps: gaps)
    }

    private static func xirrResult(rate: Decimal?, bps: Int? = nil, externalCount: Int,
                                   hasTerminal: Bool, spanDays: Int?, firstDay: String?,
                                   valuationDay: String?, multipleRoots: Bool,
                                   gaps: [FinanceXIRRGap]) -> FinanceXIRRResult {
        FinanceXIRRResult(annualizedRate: rate, annualizedBps: bps,
                          flowCount: externalCount + (hasTerminal ? 1 : 0),
                          externalFlowCount: externalCount, spanDays: spanDays,
                          firstFlowDay: firstDay, valuationDay: valuationDay,
                          multipleRootsFound: multipleRoots, gaps: gaps)
    }

    private struct XIRRTerm {
        /// 距首笔现金流日的年数，按 365 天一年折算。
        let years: Double
        let amountCents: Double
    }

    private enum XIRRRootSearch {
        case found(rate: Double, multipleRoots: Bool)
        case noRoot
        case convergenceFailed
    }

    /// 归一化 NPV：除以 Σ|现金流|·折现因子，符号与零点不变且避免极端折现因子溢出。
    private static func normalizedValue(rate: Double, terms: [XIRRTerm]) -> Double {
        guard rate > -1 else { return .nan }
        let logX = log1p(rate)
        let exponents = terms.map { -$0.years * logX }
        guard let maxExponent = exponents.max() else { return 0 }
        var numerator = 0.0
        var denominator = 0.0
        for (term, exponent) in zip(terms, exponents) {
            let weight = exp(exponent - maxExponent)
            numerator += term.amountCents * weight
            denominator += abs(term.amountCents) * weight
        }
        guard denominator > 0 else { return 0 }
        return numerator / denominator
    }

    /// 归一化后的值与斜率共用同一缩放因子，Newton 步长不受影响。
    private static func valueAndSlope(rate: Double, terms: [XIRRTerm]) -> (value: Double, slope: Double, scale: Double) {
        let logX = log1p(rate)
        let exponents = terms.map { -$0.years * logX }
        let maxExponent = exponents.max() ?? 0
        var value = 0.0
        var slope = 0.0
        var scale = 0.0
        for (term, exponent) in zip(terms, exponents) {
            let weight = exp(exponent - maxExponent)
            let scaled = term.amountCents * weight
            value += scaled
            slope += scaled * (-term.years / (1 + rate))
            scale += abs(scaled)
        }
        return (value, slope, scale)
    }

    private static func newtonRoot(terms: [XIRRTerm]) -> Double? {
        var rate = 0.1
        for _ in 0..<100 {
            let (value, slope, scale) = valueAndSlope(rate: rate, terms: terms)
            guard scale > 0, slope.isFinite, slope != 0 else { return nil }
            let next = rate - value / slope
            guard next.isFinite, next > -0.9999, abs(next) < 1e6 else { return nil }
            if abs(next - rate) <= 1e-12 {
                rate = next
                break
            }
            rate = next
        }
        let (value, _, scale) = valueAndSlope(rate: rate, terms: terms)
        guard scale > 0, value.isFinite, abs(value) <= 1e-10 * scale else { return nil }
        return rate
    }

    /// 在对数尺度上扫描 1+r ∈ [1e-4, 1e4]，返回每个符号变化区间的 x 端点。
    private static func signChangeBrackets(terms: [XIRRTerm]) -> [(low: Double, high: Double)] {
        var brackets: [(low: Double, high: Double)] = []
        var previousX = 1e-4
        var previousSign = sign(normalizedValue(rate: previousX - 1, terms: terms))
        if previousSign == 0 { brackets.append((previousX, previousX)) }
        for index in 1...640 {
            let x = pow(10.0, -4.0 + Double(index) / 80.0)
            let currentSign = sign(normalizedValue(rate: x - 1, terms: terms))
            if previousSign != 0, currentSign != 0, currentSign != previousSign {
                brackets.append((previousX, x))
            }
            if currentSign == 0 {
                brackets.append((x, x))
            }
            previousX = x
            previousSign = currentSign
        }
        return brackets
    }

    private static func sign(_ value: Double) -> Int {
        value > 0 ? 1 : (value < 0 ? -1 : 0)
    }

    private static func distanceFromZero(_ bracket: (low: Double, high: Double)) -> Double {
        if bracket.low <= 1, 1 <= bracket.high { return 0 }
        return min(abs(log(bracket.low)), abs(log(bracket.high)))
    }

    private static func bisect(_ bracket: (low: Double, high: Double),
                               terms: [XIRRTerm]) -> Double? {
        var low = bracket.low
        var high = bracket.high
        var fLow = normalizedValue(rate: low - 1, terms: terms)
        if fLow == 0 { return low - 1 }
        if low == high { return low - 1 }
        var fHigh = normalizedValue(rate: high - 1, terms: terms)
        if fHigh == 0 { return high - 1 }
        guard fLow.isFinite, fHigh.isFinite, sign(fLow) != sign(fHigh) else { return nil }
        for _ in 0..<200 {
            let mid = (low + high) / 2
            if mid == low || mid == high { break }
            let fMid = normalizedValue(rate: mid - 1, terms: terms)
            if fMid == 0 { return mid - 1 }
            if sign(fMid) == sign(fLow) {
                low = mid
                fLow = fMid
            } else {
                high = mid
                fHigh = fMid
            }
            if high - low <= 1e-15 * max(1, mid) { break }
        }
        return (low + high) / 2 - 1
    }

    private static func searchRoot(terms: [XIRRTerm]) -> XIRRRootSearch {
        let newton = newtonRoot(terms: terms)
        let brackets = signChangeBrackets(terms: terms)
        guard !brackets.isEmpty else {
            if let newton { return .found(rate: newton, multipleRoots: false) }
            return .noRoot
        }
        guard let chosen = brackets.min(by: {
            distanceFromZero($0) < distanceFromZero($1)
        }) else { return .noRoot }
        if let newton, newton + 1 >= chosen.low - 1e-9, newton + 1 <= chosen.high + 1e-9 {
            return .found(rate: newton, multipleRoots: brackets.count > 1)
        }
        guard let bisected = bisect(chosen, terms: terms) else { return .convergenceFailed }
        return .found(rate: bisected, multipleRoots: brackets.count > 1)
    }

    private static func decimalRate(from value: Double) -> Decimal {
        Decimal(string: String(format: "%.12f", value)) ?? Decimal(value)
    }

    private static func bps(rate: Decimal) -> Int {
        var exact = rate * 10_000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }
}

private let performanceUTC = TimeZone(secondsFromGMT: 0)!

private func performanceDayDate(_ day: String) -> Date? {
    guard let date = TimestampFormatting.dayDate(day, timeZone: performanceUTC),
          TimestampFormatting.dayString(date, timeZone: performanceUTC) == day else { return nil }
    return date
}

private func performanceDayDistance(from start: Date, to end: Date) -> Int {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = performanceUTC
    return calendar.dateComponents([.day], from: start, to: end).day ?? 0
}