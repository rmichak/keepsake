import KeepsakeCore
import SwiftUI

/// One person: their photos, the faces waiting to be confirmed, and how they've looked over the years.
struct PersonView: View {
    @Environment(AppModel.self) private var model
    let personId: Int64

    enum Tab: String, CaseIterable { case photos = "Photos", review = "To Confirm", faces = "All Faces" }

    @State private var tab: Tab = .photos
    @State private var person: Person?
    @State private var assets: [Asset] = []
    @State private var faces: [FaceInPhoto] = []
    @State private var suggestions: [FaceInPhoto] = []
    @State private var renaming = false
    @State private var newName = ""
    @State private var hasBirthday = false
    @State private var birthday = Date(timeIntervalSince1970: 946_684_800)
    @State private var confirmingDelete = false
    /// The face the pointer is on: its whole photo shows in the panel beside the grid.
    @State private var hovered: FaceInPhoto?
    /// The face whose photo is open large.
    @State private var expanded: FaceInPhoto?
    /// Picking several faces at once, to take the name off them or say who they really are.
    @State private var selecting = false
    @State private var selected: Set<Int64> = []
    /// The last change made here, so it can be taken back.
    @State private var lastChange: Change?
    /// Faces waiting for a new person's name to be typed.
    @State private var movingToNewPerson: [Int64] = []
    @State private var askingNewName = false
    @State private var newPersonName = ""

    struct Change {
        var before: PeopleStore.NamingSnapshot
        var text: String
    }

    private var summary: PersonSummary? { model.people.first { $0.id == personId } }
    private var name: String { person?.name ?? "Them" }
    /// Everyone else, for "It's someone else".
    private var others: [PersonSummary] {
        model.people.filter { $0.id != personId }.sorted { $0.person.name.localizedCaseInsensitiveCompare($1.person.name) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch tab {
            case .photos:
                if assets.isEmpty {
                    ContentUnavailableView("No photos yet", systemImage: "person.crop.rectangle", description: Text("Name this person's face in a photo to start."))
                } else {
                    PhotoCollection(assets: assets)
                }
            case .review: reviewGrid
            case .faces: facesGrid
            }
        }
        .navigationTitle(person?.name ?? "Person")
        .navigationSubtitle(summary.map { Format.count($0.photoCount, "photo") } ?? "")
        .task(id: "\(personId)-\(model.peopleVersion)-\(model.contentVersion)") { await load() }
        .onChange(of: tab) { endSelecting() }
        .onChange(of: personId) { endSelecting(); lastChange = nil }
        .sheet(item: $expanded) { item in
            if tab == .review {
                FaceExpandedSheet(items: suggestions, startId: item.id, personName: name,
                                  onYes: { confirm([$0.id]) }, onNo: { reject([$0.id]) },
                                  others: others, onMove: { move([$0.id], to: $1.id, named: $1.person.name) })
            } else {
                FaceExpandedSheet(items: faces, startId: item.id, personName: name,
                                  onYes: nil, onNo: { reject([$0.id]) },
                                  others: others, onMove: { move([$0.id], to: $1.id, named: $1.person.name) })
            }
        }
        .confirmationDialog("Remove \(person?.name ?? "this person")?", isPresented: $confirmingDelete) {
            Button("Remove Person", role: .destructive) { deletePerson() }
        } message: {
            Text("Their faces go back to being unnamed. No photos are affected.")
        }
        .alert("Who is it?", isPresented: $askingNewName) {
            TextField("Name", text: $newPersonName)
            Button("Move") { moveToNewPerson() }
            Button("Cancel", role: .cancel) { movingToNewPerson = [] }
        } message: {
            Text("\(Format.count(movingToNewPerson.count, "face")) will be taken off \(name) and named this instead.")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                FaceChip(faceId: summary?.coverFaceId, size: 84)
                VStack(alignment: .leading, spacing: 6) {
                    if renaming {
                        TextField("Name", text: $newName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                            .onSubmit { rename() }
                    } else {
                        Text(person?.name ?? "").font(.title.bold())
                    }
                    if let summary {
                        Text(statsLine(summary)).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Toggle("Birthday", isOn: $hasBirthday)
                            .toggleStyle(.checkbox)
                            .onChange(of: hasBirthday) { saveBirthday() }
                        if hasBirthday {
                            DatePicker("", selection: $birthday, displayedComponents: .date)
                                .labelsHidden()
                                .onChange(of: birthday) { saveBirthday() }
                        } else {
                            Text("Helps recognition follow them as they grow, and lets you search “\(person?.name ?? "name") age 5”.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                Menu {
                    Button("Rename…") { newName = person?.name ?? ""; renaming = true }
                    Menu("Merge Into") {
                        ForEach(model.people.filter { $0.id != personId }) { other in
                            Button(other.person.name) { merge(into: other.id) }
                        }
                    }
                    Divider()
                    Button("Remove Person…", role: .destructive) { confirmingDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if !yearFaces.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(yearFaces, id: \.year) { item in
                            VStack(spacing: 3) {
                                FaceChip(faceId: item.faceId, size: 46)
                                Text(String(item.year)).font(.caption2).foregroundStyle(.secondary)
                                if let age = item.age { Text("age \(age)").font(.caption2).foregroundStyle(.tertiary) }
                            }
                        }
                    }
                }
            }

            Picker("", selection: $tab) {
                Text("Photos").tag(Tab.photos)
                Text(suggestions.isEmpty ? "To Confirm" : "To Confirm (\(suggestions.count))").tag(Tab.review)
                Text("All Faces").tag(Tab.faces)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)
        }
        .padding(16)
    }

    private func statsLine(_ summary: PersonSummary) -> String {
        var parts = [Format.count(summary.photoCount, "photo")]
        if let first = summary.firstYear, let last = summary.lastYear { parts.append(first == last ? "\(first)" : "\(first)–\(last)") }
        if let age = Format.age(birth: person?.birthTime, at: WallClock.from(instant: Date())) { parts.append("now \(age)") }
        return parts.joined(separator: " · ")
    }

    /// The clearest face from each year: the person growing up, left to right.
    private var yearFaces: [(year: Int, faceId: Int64, age: Int?)] {
        var best: [Int: FaceInPhoto] = [:]
        for item in faces {
            guard let time = item.takenAt else { continue }
            let year = WallClock.components(time).year
            if best[year] == nil || item.face.quality > best[year]!.face.quality { best[year] = item }
        }
        return best.keys.sorted().map { year in
            (year, best[year]!.id, Format.age(birth: person?.birthTime, at: best[year]!.takenAt))
        }
    }

    // MARK: Picking several faces

    private static func year(_ item: FaceInPhoto) -> Int? { item.takenAt.map { WallClock.components($0).year } }

    /// Faces from photos taken before the person's birthday: certainly someone else.
    private func beforeBirth(_ list: [FaceInPhoto]) -> [FaceInPhoto] {
        guard let birth = person?.birthTime else { return [] }
        return list.filter { ($0.takenAt ?? .infinity) < birth - 30 * 86400 }
    }

    /// The bar above a grid of faces: what can be done with them, or with the ones picked.
    private func actionBar(for list: [FaceInPhoto], review: Bool) -> some View {
        HStack(spacing: 10) {
            if selecting {
                Text(selected.isEmpty ? "Click faces to pick them" : "\(selected.count) picked")
                    .font(.callout.weight(.medium))
                    .frame(minWidth: 120, alignment: .leading)
                selectMenu(for: list)
                Spacer()
                if review {
                    Button("Yes, It's \(name)") { confirm(Array(selected)) }
                        .disabled(selected.isEmpty)
                        .accessibilityIdentifier("select.yes")
                }
                Button(review ? "No, Not \(name)" : "These Aren't \(name)") { reject(Array(selected)) }
                    .disabled(selected.isEmpty)
                    .accessibilityIdentifier("select.notThem")
                someoneElseMenu(for: Array(selected))
                    .disabled(selected.isEmpty)
                Button("Done") { endSelecting() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("select.done")
            } else {
                Text(review
                     ? "Is this \(name)? Most likely first. Point at a face to see its whole photo; click it to see the photo large."
                     : "Point at a face to see its whole photo; click it to see it large. Faces marked ✨ were recognized automatically.")
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                if review {
                    Button("Yes to All \(suggestions.count)") { confirm(suggestions.map(\.id)) }
                }
                Button { selecting = true } label: { Label("Select Faces…", systemImage: "checkmark.circle") }
                    .help("Pick faces that aren't \(name), then take the name off them or say who they are")
                    .accessibilityIdentifier("select.start")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    /// Quick ways to pick many faces: by year, everything before a year, before the birthday.
    private func selectMenu(for list: [FaceInPhoto]) -> some View {
        let years = Array(Set(list.compactMap(Self.year))).sorted()
        let undated = list.filter { $0.takenAt == nil }
        let early = beforeBirth(list)
        return Menu("Pick") {
            Button("All \(list.count)") { selected = Set(list.map(\.id)) }
            Button("None") { selected = [] }
            if !early.isEmpty {
                Divider()
                Button("Before \(name)'s Birthday (\(early.count))") { selected.formUnion(early.map(\.id)) }
            }
            if years.count > 1 {
                Divider()
                Menu("Everything Before") {
                    ForEach(years.dropFirst(), id: \.self) { year in
                        let ids = list.filter { (Self.year($0) ?? .max) < year }.map(\.id)
                        Button("\(String(year)) (\(ids.count))") { selected.formUnion(ids) }
                    }
                }
                Menu("One Year") {
                    ForEach(years, id: \.self) { year in
                        let ids = list.filter { Self.year($0) == year }.map(\.id)
                        Button("\(String(year)) (\(ids.count))") { selected.formUnion(ids) }
                    }
                }
            }
            if !undated.isEmpty {
                Button("No Date (\(undated.count))") { selected.formUnion(undated.map(\.id)) }
            }
        }
        .fixedSize()
        .accessibilityIdentifier("select.pick")
    }

    private func someoneElseMenu(for ids: [Int64]) -> some View {
        Menu("It's Someone Else") {
            ForEach(others) { other in
                Button(other.person.name) { move(ids, to: other.id, named: other.person.name) }
            }
            if !others.isEmpty { Divider() }
            Button("Someone New…") { movingToNewPerson = ids; newPersonName = ""; askingNewName = true }
        }
        .fixedSize()
        .accessibilityIdentifier("select.someoneElse")
    }

    /// Says what was just done, with a way to take it back.
    @ViewBuilder
    private var undoBanner: some View {
        if let lastChange {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(lastChange.text)
                Spacer()
                Button("Undo") { undo() }
                    .accessibilityIdentifier("change.undo")
                Button { self.lastChange = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.green.opacity(0.08))
            Divider()
        }
    }

    /// When a birthday is set, faces from before it are certainly someone else.
    @ViewBuilder
    private func birthdayNotice(_ list: [FaceInPhoto]) -> some View {
        let early = beforeBirth(list)
        if !early.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("\(Format.count(early.count, "face")) \(early.count == 1 ? "is" : "are") from before \(name) was born, so \(early.count == 1 ? "it is" : "they are") someone else.")
                Spacer()
                Button("Pick Them") { selecting = true; selected.formUnion(early.map(\.id)) }
                    .accessibilityIdentifier("birthday.pick")
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.orange.opacity(0.08))
            Divider()
        }
    }

    private func endSelecting() {
        selecting = false
        selected = []
    }

    // MARK: Review

    private var reviewGrid: some View {
        VStack(spacing: 0) {
            undoBanner
            if suggestions.isEmpty {
                ContentUnavailableView("Nothing to confirm", systemImage: "checkmark.seal",
                                       description: Text("When Keepsake thinks it has found \(person?.name ?? "this person") but isn't sure, the faces appear here for a yes or no."))
            } else {
                birthdayNotice(suggestions)
                actionBar(for: suggestions, review: true)
                HStack(spacing: 0) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 150), spacing: 12)], spacing: 12) {
                        ForEach(suggestions) { item in
                            VStack(spacing: 5) {
                                FaceTile(faceId: item.id)
                                    .overlay(alignment: .topLeading) {
                                        if let time = item.takenAt {
                                            Text(String(WallClock.components(time).year))
                                                .font(.caption2).foregroundStyle(.white)
                                                .padding(.horizontal, 5).background(.black.opacity(0.5), in: Capsule()).padding(4)
                                        }
                                    }
                                    .faceContext(item, hovered: $hovered, expanded: $expanded, selecting: selecting, selected: $selected)
                                    .contextMenu { faceMenu(item) }
                                HStack(spacing: 6) {
                                    Button { confirm([item.id]) } label: { Image(systemName: "checkmark").frame(maxWidth: .infinity) }
                                        .tint(.green)
                                        .accessibilityIdentifier("review.yes")
                                    Button { reject([item.id]) } label: { Image(systemName: "xmark").frame(maxWidth: .infinity) }
                                        .tint(.red)
                                        .accessibilityIdentifier("review.no")
                                }
                                .buttonStyle(.bordered)
                                .disabled(selecting)
                            }
                        }
                    }
                    .padding(16)
                }
                .frame(maxWidth: .infinity)   // the grid takes all the room the side panel leaves
                Divider()
                FaceContextPane(item: shown(in: suggestions)) { expanded = $0 }
                }
            }
        }
    }

    /// The face whose photo the side panel shows: the one under the pointer, else the first in the list.
    private func shown(in list: [FaceInPhoto]) -> FaceInPhoto? {
        if let hovered, list.contains(where: { $0.id == hovered.id }) { return hovered }
        return list.first
    }

    /// The faces in date order, a section per year (undated last).
    private var facesByYear: [(title: String, items: [FaceInPhoto])] {
        var groups: [(title: String, items: [FaceInPhoto])] = []
        var undated: [FaceInPhoto] = []
        for item in faces {
            guard let year = Self.year(item) else { undated.append(item); continue }
            let title = String(year)
            if groups.last?.title == title { groups[groups.count - 1].items.append(item) } else { groups.append((title, [item])) }
        }
        if !undated.isEmpty { groups.append(("Date unknown", undated)) }
        return groups
    }

    private var facesGrid: some View {
        VStack(spacing: 0) {
            undoBanner
            if faces.isEmpty {
                ContentUnavailableView("No faces named yet", systemImage: "person.crop.square",
                                       description: Text("Faces named \(name), by you or automatically, appear here."))
            } else {
                birthdayNotice(faces)
                actionBar(for: faces, review: false)
                HStack(spacing: 0) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 110), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(facesByYear, id: \.title) { group in
                            Section {
                                ForEach(group.items) { item in faceCell(item) }
                            } header: {
                                yearHeader(group.title, group.items)
                            }
                        }
                    }
                    .padding(16)
                    Text("Wrong person? Click Select Faces… (or right-click a face), pick the ones that aren't \(name), and take the name off them or say who they are.")
                        .font(.caption).foregroundStyle(.secondary).padding(.bottom, 16)
                }
                .frame(maxWidth: .infinity)
                Divider()
                FaceContextPane(item: shown(in: faces)) { expanded = $0 }
                }
            }
        }
    }

    private func yearHeader(_ title: String, _ items: [FaceInPhoto]) -> some View {
        let ids = Set(items.map(\.id))
        let all = !ids.isEmpty && ids.isSubset(of: selected)
        return HStack(spacing: 8) {
            Text(title).font(.headline)
            Text(Format.count(items.count, "face")).foregroundStyle(.secondary)
            Button(all ? "Unpick" : "Pick All \(title == "Date unknown" ? "Undated" : title)") {
                selecting = true
                if all { selected.subtract(ids) } else { selected.formUnion(ids) }
            }
            .buttonStyle(.link)
            .font(.callout)
            .accessibilityIdentifier("select.year")
            Spacer()
        }
        .padding(.top, 10)
    }

    private func faceCell(_ item: FaceInPhoto) -> some View {
        FaceTile(faceId: item.id)
            .overlay(alignment: .bottom) {
                if let time = item.takenAt {
                    Text(String(WallClock.components(time).year))
                        .font(.caption2).foregroundStyle(.white)
                        .padding(.horizontal, 5).background(.black.opacity(0.5), in: Capsule()).padding(3)
                }
            }
            .overlay(alignment: .topTrailing) {
                if item.face.assignSource == .auto, !selecting {
                    Image(systemName: "sparkles").font(.caption2).foregroundStyle(.white).padding(4)
                        .help("Recognized automatically")
                }
            }
            .faceContext(item, hovered: $hovered, expanded: $expanded, selecting: selecting, selected: $selected)
            .contextMenu { faceMenu(item) }
    }

    /// Right-click on a face. Acts on all picked faces when this one is among them.
    @ViewBuilder
    private func faceMenu(_ item: FaceInPhoto) -> some View {
        let ids = selecting && selected.contains(item.id) ? Array(selected) : [item.id]
        let several = ids.count > 1 ? " (\(ids.count))" : ""
        Button("See the Whole Photo") { expanded = item }
        Divider()
        if tab == .review {
            Button("Yes, It's \(name)\(several)") { confirm(ids) }
        }
        Button("This Isn't \(name)\(several)") { reject(ids) }
        Menu("It's Someone Else\(several)") {
            ForEach(others) { other in
                Button(other.person.name) { move(ids, to: other.id, named: other.person.name) }
            }
            if !others.isEmpty { Divider() }
            Button("Someone New…") { movingToNewPerson = ids; newPersonName = ""; askingNewName = true }
        }
        if tab == .faces {
            Divider()
            Button("Use as Cover Photo") { setCover(item.id) }
        }
        if !selecting {
            Button("Select Faces…") { selecting = true; selected = [item.id] }
        }
    }

    // MARK: Actions

    private func load() async {
        guard let library = model.library else { return }
        let id = personId
        let result = await Task.detached(priority: .userInitiated) { () -> (Person?, [Asset], [FaceInPhoto], [FaceInPhoto]) in
            let person = try? library.db.read { try Person.fetchOne($0, key: id) }
            return (person, (try? library.assets(in: .person(id))) ?? [], (try? library.faces(ofPerson: id)) ?? [], (try? library.suggestions(forPerson: id)) ?? [])
        }.value
        guard result.0 != nil else { model.selection = .people; return }
        if person?.id != result.0?.id || person?.birthDate != result.0?.birthDate {
            hasBirthday = result.0?.birthDate != nil
            if let time = result.0?.birthTime { birthday = Date(timeIntervalSince1970: time - Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: time)))) }
        }
        person = result.0
        if model.openReviewTab {
            model.openReviewTab = false
            tab = .review
        }
        if model.openFacesTab {
            model.openFacesTab = false
            tab = .faces
        }
        if assets != result.1 { assets = result.1 }
        faces = result.2
        suggestions = result.3
        // Picked faces that have since gone (named elsewhere, recognized again) are no longer picked.
        let present = Set(faces.map(\.id)).union(suggestions.map(\.id))
        if !selected.isSubset(of: present) { selected.formIntersection(present) }
    }

    /// Makes a change to some faces, keeping how they were so it can be undone.
    private func change(_ ids: [Int64], _ text: String, _ apply: (PeopleStore) throws -> Void) {
        guard let library = model.library, !ids.isEmpty else { return }
        let store = PeopleStore(library: library)
        do {
            let before = try store.snapshot(faceIds: ids)
            try apply(store)
            lastChange = Change(before: before, text: text)
        } catch {
            model.message = "That didn't work: \(error.localizedDescription)"
            return
        }
        let gone = Set(ids)
        suggestions.removeAll { gone.contains($0.id) }
        faces.removeAll { gone.contains($0.id) }
        selected.subtract(gone)
        if selected.isEmpty, selecting, faces.isEmpty && suggestions.isEmpty { selecting = false }
        model.peopleChanged()
    }

    private func confirm(_ ids: [Int64]) {
        change(ids, "Named \(Format.count(ids.count, "face")) \(name).") {
            try $0.assign(faceIds: ids, to: personId, source: .confirmed)
        }
    }

    private func reject(_ ids: [Int64]) {
        change(ids, "Took \(name)'s name off \(Format.count(ids.count, "face")). Keepsake won't name \(ids.count == 1 ? "it" : "them") \(name) again.") {
            try $0.reject(faceIds: ids, personId: personId)
        }
    }

    private func move(_ ids: [Int64], to other: Int64, named otherName: String) {
        change(ids, "Moved \(Format.count(ids.count, "face")) from \(name) to \(otherName).") {
            try $0.move(faceIds: ids, from: personId, to: other)
        }
    }

    private func moveToNewPerson() {
        let typed = newPersonName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = movingToNewPerson
        movingToNewPerson = []
        guard let library = model.library, !typed.isEmpty, !ids.isEmpty else { return }
        guard let other = try? PeopleStore(library: library).person(named: typed), let otherId = other.id, otherId != personId else {
            model.message = "“\(typed)” is this person's own name."
            return
        }
        move(ids, to: otherId, named: other.name)
    }

    private func undo() {
        guard let library = model.library, let lastChange else { return }
        do {
            try PeopleStore(library: library).restore(lastChange.before)
        } catch {
            model.message = "Couldn't undo: \(error.localizedDescription)"
        }
        self.lastChange = nil
        model.peopleChanged()
    }

    private func rename() {
        renaming = false
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard let library = model.library, var updated = person, !trimmed.isEmpty, trimmed != updated.name else { return }
        updated.name = trimmed
        do {
            try PeopleStore(library: library).update(updated)
            person = updated
            model.peopleChanged()
        } catch {
            model.message = "There is already someone called “\(trimmed)”. Use Merge Into to combine them."
        }
    }

    private func saveBirthday() {
        guard let library = model.library, var updated = person else { return }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let value: String? = hasBirthday ? formatter.string(from: birthday) : nil
        guard value != updated.birthDate else { return }
        updated.birthDate = value
        try? PeopleStore(library: library).update(updated)
        person = updated
        model.peopleChanged()
    }

    private func setCover(_ faceId: Int64) {
        guard let library = model.library, var updated = person else { return }
        updated.coverFaceId = faceId
        try? PeopleStore(library: library).update(updated)
        person = updated
        model.refreshSummaries()
    }

    private func merge(into other: Int64) {
        guard let library = model.library else { return }
        try? PeopleStore(library: library).merge(personId: personId, into: other)
        model.peopleChanged()
        model.selection = .person(other)
    }

    private func deletePerson() {
        guard let library = model.library else { return }
        try? PeopleStore(library: library).delete(personId: personId)
        model.peopleChanged()
        model.selection = .people
    }
}
