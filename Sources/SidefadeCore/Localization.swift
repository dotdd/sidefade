import Foundation

public enum L10n {
    public static func text(_ english: StaticString, _ arguments: CVarArg...) -> String {
        let key = english.description
        let localized = Bundle.main.localizedString(forKey: key, value: key, table: nil)
        guard !arguments.isEmpty else { return localized }
        return String(format: localized, locale: .current, arguments: arguments)
    }
}
