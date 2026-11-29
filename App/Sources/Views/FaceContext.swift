import KeepsakeCore
import SwiftUI

/// The whole photo a face came from, with that face outlined.
///
/// A face crop on its own is often not enough to tell who it is; the rest of the picture —
/// who else is there, where it was, what they are wearing — usually settles it.
struct FaceContextImage: View {
    @Environment(AppModel.self) private var model
    let item: FaceInPhoto
    /// Load the original (fetched from the cloud drive if need be) instead of the small preview kept on this Mac.
    var fullSize = false
    /// When set, the view takes exactly the size the picture needs to fit inside this box, so
    /// whatever sits beside or below it lines up with the picture rather than with empty space.
    var box: CGSize?

    @State private var image: NSImage?
    @State private var loadingOriginal = false

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: fitted(image)?.width, height: fitted(image)?.height)
                    .overlay {
                        // The overlay has exactly the picture's frame, so the face's position (stored as
                        // fractions of the picture) maps straight onto it.
                        GeometryReader { geo in
                            let face = item.face
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(Color.yellow, lineWidth: fullSize ? 3 : 2)
                                .shadow(color: .black.opacity(0.7), radius: 2)
                                .frame(width: max(14, face.w * geo.size.width), height: max(14, face.h * geo.size.height))
                                .position(x: (face.x + face.w / 2) * geo.size.width, y: (face.y + face.h / 2) * geo.size.height)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if loadingOriginal {
                            ProgressView().controlSize(.small).padding(8).background(.black.opacity(0.4), in: Circle()).padding(8)
                        }
                    }
            } else {
                Rectangle().fill(.quaternary).overlay { ProgressView().controlSize(.small) }
                    .frame(width: box?.width, height: box.map { $0.width * 0.7 })
            }
        }
        .task(id: "\(item.id)-\(fullSize)") { await load() }
    }

    /// The picture's size when fitted inside `box`, keeping its shape.
    private func fitted(_ image: NSImage) -> CGSize? {
        guard let box, image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(box.width / image.size.width, box.height / image.size.height)
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    private func load() async {
        guard let library = model.library else { return }
        let assetId = item.face.assetId
        // The small preview is on this Mac, so it shows at once.
        let preview = library.thumbnailURL(assetId: assetId)
        image = ImageCache.shared.cached(preview)
        if image == nil { image = await ImageCache.shared.image(at: preview) }
        guard fullSize, !Task.isCancelled else { return }

        loadingOriginal = true
        let original = await Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard let asset = try? library.asset(id: assetId), asset.mediaType == .photo,
                  let cg = ImageLoader.loadImage(url: library.url(for: asset), maxPixel: 2600) else { return nil }
            // Opening an online-only original brought it back to this Mac; note that so it is released again later.
            if asset.released { OriginalsStore.markLocal(library: library, assetId: assetId) }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
        guard !Task.isCancelled else { return }
        loadingOriginal = false
        if let original { image = original }
    }
}

/// Beside a grid of faces: the whole photo behind whichever face the pointer is on.
struct FaceContextPane: View {
    @Environment(AppModel.self) private var model
    let item: FaceInPhoto?
    let onExpand: (FaceInPhoto) -> Void

    @State private var asset: Asset?
    @State private var others: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let item {
                FaceContextImage(item: item, box: CGSize(width: 312, height: 400))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { onExpand(item) }
                    .help("Click to see it full size")
                Text(Format.longDate(item.takenAt)).font(.callout)
                if let place = asset?.placeSummary {
                    Label(place, systemImage: "mappin.and.ellipse").font(.callout).foregroundStyle(.secondary)
                }
                if !others.isEmpty {
                    Label("Also in this photo: \(others.joined(separator: ", "))", systemImage: "person.2")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button { onExpand(item) } label: { Label("See Full Size", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .accessibilityIdentifier("faces.expand")
            } else {
                Text("Point at a face to see the whole photo it came from. Click it to see the photo full size.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 340, alignment: .topLeading)
        .task(id: item?.id) {
            guard let library = model.library, let item else { asset = nil; others = []; return }
            let assetId = item.face.assetId, faceId = item.id
            let loaded = await Task.detached(priority: .userInitiated) { () -> (Asset?, [String]) in
                let named = ((try? library.faces(inAsset: assetId)) ?? []).filter { $0.face.id != faceId }.compactMap { $0.person?.name }
                var seen = Set<String>()
                return (try? library.asset(id: assetId), named.filter { seen.insert($0).inserted })
            }.value
            guard !Task.isCancelled else { return }
            asset = loaded.0
            others = loaded.1
        }
    }
}

/// A face's photo, large, with the answer buttons right there and arrow keys to move on.
struct FaceExpandedSheet: View {
    @Environment(\.dismiss) private var dismiss
    let items: [FaceInPhoto]
    let startId: Int64
    let personName: String
    /// Nil when the faces already carry the name; then only "this isn't them" is offered.
    let onYes: ((FaceInPhoto) -> Void)?
    let onNo: (FaceInPhoto) -> Void
    /// "It's someone else": the face and the person it really is.
    var others: [PersonSummary] = []
    var onMove: ((FaceInPhoto, PersonSummary) -> Void)?

    @State private var currentId: Int64?
    @FocusState private var focused: Bool

    private var index: Int? {
        let id = currentId ?? startId
        return items.firstIndex { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let index {
                let item = items[index]
                FaceContextImage(item: item, fullSize: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                Divider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Format.longDate(item.takenAt))
                        Text("\(index + 1) of \(items.count) · use ← → to move").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { step(-1) } label: { Image(systemName: "arrow.left") }.disabled(index == 0)
                    Button { step(1) } label: { Image(systemName: "arrow.right") }.disabled(index >= items.count - 1)
                    if let onMove, !others.isEmpty {
                        Menu("It's Someone Else") {
                            ForEach(others) { other in
                                Button(other.person.name) { answer(item) { onMove($0, other) } }
                            }
                        }
                        .fixedSize()
                        .accessibilityIdentifier("expanded.someoneElse")
                    }
                    if let onYes {
                        Button("No, Not \(personName)") { answer(item, with: onNo) }
                            .accessibilityIdentifier("expanded.no")
                        Button("Yes, It's \(personName)") { answer(item, with: onYes) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("expanded.yes")
                    } else {
                        Button("This Isn't \(personName)") { answer(item, with: onNo) }
                            .accessibilityIdentifier("expanded.no")
                    }
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("expanded.close")
                }
                .padding(12)
            } else {
                ContentUnavailableView("Nothing left to look at", systemImage: "checkmark.seal")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 860, idealWidth: 1100, minHeight: 620, idealHeight: 780)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onAppear { focused = true }
    }

    private func step(_ delta: Int) {
        guard let index, items.indices.contains(index + delta) else { return }
        currentId = items[index + delta].id
    }

    /// Records the answer and moves straight to the neighbouring face, so a run of them goes quickly.
    private func answer(_ item: FaceInPhoto, with action: (FaceInPhoto) -> Void) {
        let position = index ?? 0
        let next = items.indices.contains(position + 1) ? items[position + 1].id
            : (items.indices.contains(position - 1) ? items[position - 1].id : nil)
        action(item)
        if let next { currentId = next } else { dismiss() }
    }
}

extension View {
    /// Makes a face tile show its whole photo in the side panel while the pointer is on it,
    /// and open that photo large when clicked. While `selecting`, a click picks the face instead.
    func faceContext(_ item: FaceInPhoto, hovered: Binding<FaceInPhoto?>, expanded: Binding<FaceInPhoto?>,
                     selecting: Bool = false, selected: Binding<Set<Int64>>? = nil) -> some View {
        let isSelected = selected?.wrappedValue.contains(item.id) ?? false
        let click = {
            if selecting, let selected {
                if isSelected { selected.wrappedValue.remove(item.id) } else { selected.wrappedValue.insert(item.id) }
            } else {
                expanded.wrappedValue = item
            }
        }
        return self
            .opacity(selecting && !isSelected ? 0.75 : 1)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 4)
                } else if hovered.wrappedValue?.id == item.id {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(selecting ? 0.5 : 1), lineWidth: 3)
                }
            }
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.4))
                        .shadow(color: .black.opacity(0.5), radius: 1)
                        .padding(5)
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hovered.wrappedValue = item }
            }
            .onTapGesture(perform: click)
            .accessibilityElement()
            .accessibilityLabel(selecting
                ? "Face from \(Format.day(item.takenAt)), \(isSelected ? "selected" : "not selected")"
                : "Face from \(Format.day(item.takenAt)). Opens the whole photo.")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("face.tile")
            .accessibilityAction { click() }
    }
}
