import KeepsakeCore
import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var result: SearchResult?

    var body: some View {
        VStack(spacing: 0) {
            if let result {
                header(result)
                Divider()
                if result.assets.isEmpty {
                    ContentUnavailableView {
                        Label("No photos match", systemImage: "magnifyingglass")
                    } description: {
                        Text(explanation(result))
                    }
                } else {
                    PhotoCollection(assets: result.assets)
                }
            } else {
                examples
            }
        }
        .navigationTitle("Search")
        .navigationSubtitle(result.map { Format.count($0.total, "photo") } ?? "")
        .task(id: "\(model.activeSearch)|\(model.contentVersion)|\(model.peopleVersion)") {
            guard let library = model.library, !model.activeSearch.isEmpty else { result = nil; return }
            let text = model.activeSearch
            result = await Task.detached(priority: .userInitiated) { try? SearchEngine(library: library).search(text) }.value
        }
    }

    /// Shows how the search was understood, so a surprising result can be traced to a word.
    private func header(_ result: SearchResult) -> some View {
        HStack(spacing: 8) {
            Text("Looking for").foregroundStyle(.secondary)
            if result.query.chips.isEmpty {
                Text("“\(model.activeSearch)”")
            }
            ForEach(result.query.chips, id: \.self) { chip in
                Text(chip)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.tint.opacity(0.15), in: Capsule())
            }
            Spacer()
            if result.total > result.assets.count {
                Text("Showing the newest \(result.assets.count.formatted())").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private func explanation(_ result: SearchResult) -> String {
        if result.query.isEmpty { return "Try naming a person, a place, something in the picture, or a year." }
        if !result.unmatched.isEmpty {
            return "Nothing in your library matches “\(result.unmatched.joined(separator: "”, “"))”. If that's a person, name them in People first. If it's a place, photos need a location or a folder name that mentions it."
        }
        if result.query.people.count > 1 {
            return "No single photo has \(result.query.people.map(\.name).joined(separator: ", ")) together with everything else you asked for. Try fewer conditions."
        }
        return "Each part matches some photos, but no photo matches all of them. Try fewer conditions."
    }

    private var examples: some View {
        let names = model.people.prefix(3).map(\.person.name)
        var ideas: [String] = []
        if let first = names.first {
            ideas.append("\(first) at the beach")
            ideas.append("\(first) at Disney World")
            if names.count >= 2 { ideas.append("\(names.joined(separator: " and ")) together") }
            ideas.append("\(first) in 2015")
            ideas.append("\(first) alone")
        }
        ideas += ["Christmas 2018", "sunset in Hawaii", "birthday cake", "snow", "videos from last year", "summer 2019 pool"]
        return ContentUnavailableView {
            Label("Search your photos", systemImage: "magnifyingglass")
        } description: {
            VStack(spacing: 10) {
                Text("Type who, where, what or when in the search field, in plain words.")
                FlowLayout(spacing: 8) {
                    ForEach(ideas, id: \.self) { idea in
                        Button(idea) { model.runSearch(idea) }
                            .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: 520)
            }
        }
    }
}
