import SwiftUI

/// Dynamic filter sheet exposed by an extension. Thin alias kept for compatibility; the full
/// implementation lives in `Features/Browse/SourceFilterSheet.swift`.
struct S6FilterSheet: View {
    let definitions: [FilterDefinition]
    let initial: [String: String]
    let onApply: ([String: String]) -> Void

    init(definitions: [FilterDefinition], initial: [String: String], onApply: @escaping ([String: String]) -> Void) {
        self.definitions = definitions
        self.initial = initial
        self.onApply = onApply
    }

    var body: some View {
        SourceFilterSheet(
            definitions: definitions,
            initial: initial,
            onApply: onApply
        )
    }
}
