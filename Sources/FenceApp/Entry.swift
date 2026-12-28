import FenceCore
import Foundation

/// One line of what stays out of iCloud in a folder, in words, with what of it there is.
struct Entry: Identifiable, Equatable {
    /// A ready-made kind has several, and an exception for a folder has two.
    let rules: [String]
    let title: String
    let words: String
    /// Stays in iCloud although another rule matches it.
    let isException: Bool
    var items: [Item] = []

    var id: [String] { rules }
}

extension Entry {
    /// In the order of the rules. A ready-made kind stands where the first of its rules is. `items` has what each rule matches.
    static func list(_ rules: [String], items: [String: [Item]]) -> [Entry] {
        var left = Set(rules), entries: [Entry] = []   // a list can have a thousand lines
        for rule in rules where left.contains(rule) {
            let kind = RuleSet.allCases.first { $0.rules.contains(rule) && left.isSuperset(of: $0.rules) }
            let meaning = RuleMeaning(rule), inside = String(rule.dropLast(2))
            // What is written to keep a folder in iCloud.
            let isPair = rule.isException && rule.hasSuffix("/**") && left.contains(inside)
            let rules = kind?.rules ?? (isPair ? [rule, inside] : [rule])
            left.subtract(rules)
            entries.append(Entry(rules: rules, title: RuleFile.visible(kind?.title ?? meaning?.title ?? rule),
                                 words: isPair ? "stays in iCloud" : kind == nil ? meaning?.words ?? "a pattern" : names(rules),
                                 isException: rule.isException, items: Self.items(of: rules, in: items)))
        }
        return entries
    }

    /// The biggest first.
    static func items(of rules: [String], in items: [String: [Item]]) -> [Item] {
        rules.flatMap { items[$0] ?? [] }.sorted { ($1.size, $0.path) < ($0.size, $1.path) }
    }

    /// `node_modules, .next`
    static func names(_ rules: [String]) -> String { rules.map { $0.replacingOccurrences(of: "/", with: "") }.joined(separator: ", ") }
}

extension RuleSet {
    /// Not "Web projects": next to a tick, that reads as if the projects themselves left iCloud.
    var title: String {
        switch self {
        case .node: return "Web packages and build files"
        case .python: return "Python packages and caches"
        case .terraform: return "Terraform plug-ins"
        }
    }
}

extension Item {
    /// A tool can make it again.
    var isMade: Bool { isFolder && RuleSet.isMade(path) }
}

extension RuleMeaning {
    /// As short as a name. The star is known from searching.
    var title: String {
        switch kind {
        case .named, .at: return name
        case .beginning: return name + "*"
        case .ending: return "*" + name
        case .containing: return "*" + name + "*"
        case .everythingIn: return name.isEmpty ? "Everything" : name
        }
    }

    var words: String {
        let all = isFolder ? "every folder" : "everything", words: String
        switch kind {
        case .named: words = all + " with this name"
        case .beginning: words = all + " that begins like this"
        case .ending: words = all + " that ends like this"
        case .containing: words = all + " with this in its name"
        case .at: words = isFolder ? "only this folder" : "only this one"
        case .everythingIn: words = name.isEmpty ? "in this folder" : "everything in it"
        }
        return words + (isException ? " stays in iCloud" : "")
    }
}
