import KeepsakeCore
import SwiftUI

/// Everyone Keepsake knows, and the faces it is still waiting to be told about.
struct PeopleView: View {
    @Environment(AppModel.self) private var model
    @State private var clusters: [FaceCluster] = []
    @State private var opened: FaceCluster?
    @State private var loaded = false
    @State private var confirmingSetAside = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !model.people.isEmpty {
                    Text("People").font(.title2.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 170), spacing: 16)], spacing: 18) {
                        ForEach(model.people) { summary in
                            Button { model.selection = .person(summary.id) } label: { PersonCard(summary: summary) }
                                .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Who is this?").font(.title2.bold())
                    Text("Faces Keepsake has found but can't name yet, grouped by who they look like. Name a group once and that person is recognized from then on — in photos already here and in new ones. Children show up as several groups at different ages; give them all the same name and Keepsake learns the whole span.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if clusters.isEmpty && loaded {
                    Text(model.stats.total == 0 ? "Add some photos first." : (model.status.pendingAnalysis > 0 ? "Still looking through your photos for faces…" : "Every face has been named or set aside."))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 20)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 14)], spacing: 14) {
                    ForEach(clusters) { cluster in
                        ClusterCard(cluster: cluster, open: { opened = cluster }, done: reload)
                    }
                }

                if clusters.count > 6 {
                    HStack {
                        Spacer()
                        Button("I've Named Everyone I Know — Set the Rest Aside…") { confirmingSetAside = true }
                        Spacer()
                    }
                    .padding(.top, 6)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("People")
        .navigationSubtitle("\(Format.count(model.people.count, "person", "people")) named · \(Format.count(model.stats.unnamedGroups, "group")) to look at")
        .confirmationDialog("Set aside every group you haven't named?", isPresented: $confirmingSetAside) {
            Button("Set Aside \(Format.count(model.stats.unnamedGroups, "Group"))") {
                guard let library = model.library else { return }
                _ = try? PeopleStore(library: library).setAsideAllUnnamedGroups()
                model.facesSetAside()
            }
        } message: {
            Text("Use this once the people you care about are named. The rest — strangers, classmates, faces in the crowd — stop appearing here. Any face can still be named by clicking it in its photo, and new photos of people you've named are still recognized.")
        }
        .sheet(item: $opened) { cluster in
            ClusterSheet(cluster: cluster) { reload() }
        }
        .task(id: model.peopleVersion) { await load() }
    }

    private func reload() {
        model.peopleChanged()
    }

    private func load() async {
        guard let library = model.library else { return }
        let result = await Task.detached(priority: .userInitiated) { (try? PeopleStore(library: library).clusters(minimumSize: 3, limit: 240)) ?? [] }.value
        clusters = result
        loaded = true
        if model.openFirstCluster, let first = result.first {
            model.openFirstCluster = false
            opened = first
        }
    }
}

struct PersonCard: View {
    let summary: PersonSummary

    var body: some View {
        VStack(spacing: 6) {
            FaceChip(faceId: summary.coverFaceId, size: 104)
                .overlay(alignment: .topTrailing) {
                    if summary.suggestionCount > 0 {
                        Text("\(summary.suggestionCount)")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(.orange, in: Capsule())
                            .foregroundStyle(.white)
                            .help("\(summary.suggestionCount) faces to confirm")
                    }
                }
            Text(summary.person.name).font(.headline).lineLimit(1)
            Text(Format.count(summary.photoCount, "photo")).font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

struct ClusterCard: View {
    @Environment(AppModel.self) private var model
    let cluster: FaceCluster
    let open: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                HStack(spacing: -10) {
                    ForEach(cluster.sampleFaceIds.prefix(5), id: \.self) { id in
                        FaceChip(faceId: id, size: 52)
                            .overlay(Circle().strokeBorder(.background, lineWidth: 2))
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)

            Text(Format.count(cluster.count, "photo")).font(.subheadline).foregroundStyle(.secondary)

            if let name = cluster.suggestedName, let personId = cluster.suggestedPersonId {
                Text("Looks like \(name)").font(.headline)
                HStack {
                    Button("Yes") { confirm(personId) }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("cluster.yes")
                    Button("Review…", action: open)
                    Spacer()
                }
            } else {
                HStack {
                    Button("Name…", action: open).buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("cluster.name")
                    Button("Not Someone I Know") { ignore() }
                    Spacer()
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    // Both act on the faces this card showed, as far as they are still waiting: a regroup in the
    // background may have renumbered the piles since the list was loaded.
    private func confirm(_ personId: Int64) {
        guard let library = model.library else { return }
        let store = PeopleStore(library: library)
        if let ids = try? store.stillWaiting(cluster.faceIds) {
            try? store.assign(faceIds: ids, to: personId, source: .confirmed)
        }
        done()
    }

    private func ignore() {
        guard let library = model.library else { return }
        let store = PeopleStore(library: library)
        if let ids = try? store.stillWaiting(cluster.faceIds) { try? store.setIgnored(faceIds: ids, true) }
        model.facesSetAside()
    }
}

/// All the faces in one group, to check before naming them.
struct ClusterSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let cluster: FaceCluster
    let done: () -> Void

    @State private var faces: [FaceInPhoto] = []
    @State private var excluded = Set<Int64>()
    @State private var name = ""
    @FocusState private var typing: Bool

    private var included: [Int64] { faces.map(\.id).filter { !excluded.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Who is this?").font(.title2.bold())
            Text("Click any face that doesn't belong to leave it out.").foregroundStyle(.secondary)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 110), spacing: 8)], spacing: 8) {
                    ForEach(faces) { item in
                        FaceTile(faceId: item.id)
                            .opacity(excluded.contains(item.id) ? 0.25 : 1)
                            .overlay(alignment: .topTrailing) {
                                if excluded.contains(item.id) {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red).padding(4)
                                }
                            }
                            .overlay(alignment: .bottom) {
                                if let time = item.takenAt {
                                    Text(String(WallClock.components(time).year))
                                        .font(.caption2).foregroundStyle(.white)
                                        .padding(.horizontal, 5).background(.black.opacity(0.5), in: Capsule()).padding(3)
                                }
                            }
                            .onTapGesture {
                                if excluded.contains(item.id) { excluded.remove(item.id) } else { excluded.insert(item.id) }
                            }
                            .accessibilityElement()
                            .accessibilityLabel(excluded.contains(item.id) ? "Face, left out" : "Face, included")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("clusterSheet.face")
                            .accessibilityAction {
                                if excluded.contains(item.id) { excluded.remove(item.id) } else { excluded.insert(item.id) }
                            }
                    }
                }
                .padding(2)
            }
            .frame(minHeight: 260)

            HStack {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .focused($typing)
                    .onSubmit { assign() }
                    .accessibilityIdentifier("clusterSheet.name")
                if !model.people.isEmpty {
                    Menu("Existing Person") {
                        ForEach(model.people) { summary in
                            Button(summary.person.name) { name = summary.person.name }
                        }
                    }
                    .fixedSize()
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set Aside") { ignore() }
                    .help("Not someone I know — stop showing these faces")
                Button("Name \(Format.count(included.count, "Face"))") { assign() }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || included.isEmpty)
                    .accessibilityIdentifier("clusterSheet.confirm")
            }
        }
        .padding(20)
        .frame(width: 760, height: 580)
        .task {
            guard let library = model.library else { return }
            faces = (try? library.waitingFaces(ids: Array(cluster.faceIds.prefix(600)))) ?? []
            name = cluster.suggestedName ?? ""
            typing = true
        }
    }

    private func assign() {
        guard let library = model.library else { return }
        let store = PeopleStore(library: library)
        guard let person = try? store.person(named: name), let personId = person.id else { return }
        try? store.assign(faceIds: (try? store.stillWaiting(included)) ?? [], to: personId, source: .confirmed)
        // Faces left out are told apart from this person for good.
        try? store.reject(faceIds: Array(excluded), personId: personId)
        dismiss()
        done()
    }

    private func ignore() {
        guard let library = model.library else { return }
        try? PeopleStore(library: library).setIgnored(faceIds: included, true)
        dismiss()
        model.facesSetAside()
    }
}
