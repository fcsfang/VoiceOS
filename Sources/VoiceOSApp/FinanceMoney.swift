import VoiceOSCore

/// 财务页金额的唯一格式化入口。隐藏时统一返回「金额已隐藏」，
/// 数字、图表读数与辅助功能标签因此不会各自漏出。
enum FinanceMoney {
    static let hiddenText = "金额已隐藏"

    static func text(cents: Int64, hidden: Bool) -> String {
        hidden ? hiddenText : FinanceLedger.formatAmount(cents: cents)
    }

    static func currencyText(cents: Int64, currency: String, hidden: Bool) -> String {
        guard !hidden else { return hiddenText }
        let symbol = currencySymbol(currency)
        let amount = FinanceLedger.formatAmount(cents: cents)
        return cents < 0 ? "-" + symbol + amount.dropFirst() : symbol + amount
    }

    static func signedCurrencyText(cents: Int64, currency: String = "CNY", hidden: Bool) -> String {
        guard !hidden else { return hiddenText }
        let amount = currencyText(cents: cents, currency: currency, hidden: false)
        return cents > 0 ? "+" + amount : amount
    }

    static func currencySymbol(_ code: String) -> String {
        code == "CNY" ? "¥" : code + " "
    }

    static func currencyLabel(_ code: String) -> String {
        switch code {
        case "CNY": "人民币"
        case "USD": "美元"
        case "EUR": "欧元"
        case "JPY": "日元"
        case "HKD": "港币"
        case "GBP": "英镑"
        case "CHF": "瑞士法郎"
        case "AUD": "澳元"
        case "CAD": "加元"
        case "SGD": "新加坡元"
        default: code
        }
    }

    static func deltaText(cents: Int64, currency: String, hidden: Bool) -> String {
        guard !hidden else { return hiddenText }
        if cents == 0 { return "与上月持平" }
        return "较上月 " + signedCurrencyText(cents: cents, currency: currency, hidden: false)
    }

    static func yuanPhrase(cents: Int64, hidden: Bool) -> String {
        hidden ? hiddenText : FinanceSavings.yuanText(cents: cents) + " 元"
    }
}
