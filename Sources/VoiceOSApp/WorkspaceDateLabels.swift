import Foundation

enum WorkspaceDateLabels {
    private static let monthAndDay = formatter("M月d日")
    private static let yearMonthAndDay = formatter("yyyy年M月d日")
    private static let yearMonthLabel = formatter("yyyy年M月")
    private static let clock = formatter("HH:mm")

    static func monthDay(_ date: Date) -> String {
        monthAndDay.string(from: date)
    }

    static func yearMonth(_ date: Date) -> String {
        yearMonthLabel.string(from: date)
    }

    static func relativeDay(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "今天" }
        if calendar.isDateInYesterday(date) { return "昨天" }
        return calendar.isDate(date, equalTo: Date(), toGranularity: .year)
            ? monthDay(date) : yearMonthAndDay.string(from: date)
    }

    static func time(_ date: Date) -> String {
        clock.string(from: date)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = format
        return formatter
    }
}
