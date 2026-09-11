import Foundation

nonisolated enum IDFMDateFormatter {
    private static var navitiaFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        return formatter
    }

    static func parse(_ string: String) -> Date? {
        navitiaFormatter.date(from: string)
    }

    static func format(_ date: Date) -> String {
        navitiaFormatter.string(from: date)
    }
}
