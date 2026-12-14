import Foundation

/// Your own boards go here (Plugins.swift).
enum PrivatePlugins {
    static let list: [TakesPlugin] = []
    static let features: [FeatureEntry] = []
    static let ruleAreas: [(id: String, title: String, icon: String)] = []
    nonisolated static func withRuleWrite(_ root: URL, _ change: () -> Void) { change() }
}
