import KeepsakeCore
import SwiftUI

/// Photos that are the same picture saved more than once (other sizes, re-saves, bursts).
/// Choosing which to keep only hides the others; nothing is deleted.
struct LookAlikesView: View {
    @Environment(AppModel.self) private var model
    @State private var groups: [NearDuplicates.Group] = []
    @State private var loaded = false
    @State private var confirmingAll = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GroupBox {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "checkmark.seal.fill").font(.title).foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Exact duplicates are already handled").font(.headline)
                            Text(model.stats.exactDuplicates == 0
                                 ? "When the same file turns up in more than one folder, the library keeps it once. None found so far."
                                 : "\(model.stats.exactDuplicates.formatted()) files in your folders were identical copies of photos already in the library, so they were not stored again (\(Format.bytes(model.stats.exactDuplicateBytes)) of repeats). Each photo remembers every place it was found.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                    }
                    .padding(6)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Look-alikes").font(.title2.bold())
                        Text("The same picture at different sizes, re-saved, or shot twice in a row. Keep the best and hide the rest — hidden photos stay in the library and can be brought back from Hidden.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if !groups.isEmpty {
                        Button("Keep Best of All \(groups.count)…") { confirmingAll = true }
                    }
                }

                if groups.isEmpty && loaded {
                    Text(model.status.pendingAnalysis > 0 ? "Still analyzing photos; look-alikes appear as they are found." : "No look-alikes waiting for a decision.")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                }

                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(groups) { group in
                        GroupRow(group: group) { keep in
                            resolve(group, keep: keep)
                        }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Look-alikes")
        .navigationSubtitle(Format.count(groups.count, "group"))
        .task(id: model.contentVersion) { await load() }
        .confirmationDialog("Keep the best photo in each of \(groups.count) groups?", isPresented: $confirmingAll) {
            Button("Keep Best, Hide the Rest") {
                guard let library = model.library else { return }
                _ = try? NearDuplicates.resolveAll(library: library)
                model.photosChanged()
            }
        } message: {
            Text("“Best” means the most pixels, then the largest file. The others are hidden, not deleted.")
        }
    }

    private func resolve(_ group: NearDuplicates.Group, keep: Int64?) {
        guard let library = model.library else { return }
        if let keep {
            try? NearDuplicates.resolve(library: library, groupId: group.id, keepId: keep)
        } else {
            try? NearDuplicates.dismiss(library: library, groupId: group.id)
        }
        groups.removeAll { $0.id == group.id }
        model.photosChanged()
    }

    private func load() async {
        guard let library = model.library else { return }
        let result = await Task.detached(priority: .userInitiated) { (try? NearDuplicates.groups(library: library, limit: 300)) ?? [] }.value
        groups = result
        loaded = true
    }
}

private struct GroupRow: View {
    let group: NearDuplicates.Group
    /// Called with the photo to keep, or nil for "these are different photos, keep all".
    let decide: (Int64?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(group.assets.filter { !$0.hidden }) { asset in
                        VStack(alignment: .leading, spacing: 4) {
                            Thumbnail(assetId: asset.id ?? 0)
                                .frame(width: 170, height: 130)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(alignment: .topLeading) {
                                    if asset.id == group.bestId {
                                        Text("Best").font(.caption2.weight(.bold)).foregroundStyle(.white)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(.green, in: Capsule()).padding(5)
                                    }
                                }
                            Text(asset.originalName).font(.caption).lineLimit(1).truncationMode(.middle)
                            Text(details(asset)).font(.caption2).foregroundStyle(.secondary)
                            Button("Keep This One") { decide(asset.id) }
                                .controlSize(.small)
                        }
                        .frame(width: 170, alignment: .leading)
                    }
                }
            }
            HStack {
                Button("Keep Best") { decide(group.bestId) }.buttonStyle(.borderedProminent).controlSize(.small)
                    .accessibilityIdentifier("lookalike.keepBest")
                Button("They're Different — Keep All") { decide(nil) }.controlSize(.small)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private func details(_ asset: Asset) -> String {
        var parts: [String] = []
        if let w = asset.width, let h = asset.height { parts.append("\(w)×\(h)") }
        parts.append(Format.bytes(asset.fileSize))
        parts.append(Format.day(asset.takenAt))
        return parts.joined(separator: " · ")
    }
}
