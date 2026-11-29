import KeepsakeCore
import MapKit
import SwiftUI

/// Photos by where they were taken: a map of pins, and the photos behind each pin.
struct PlacesView: View {
    @Environment(AppModel.self) private var model
    @State private var places: [PlaceCluster] = []
    @State private var selected: PlaceCluster?
    @State private var assets: [Asset] = []
    @State private var camera: MapCameraPosition = .automatic
    @State private var loaded = false

    var body: some View {
        Group {
            if places.isEmpty && loaded {
                ContentUnavailableView("No places yet", systemImage: "map",
                                       description: Text("Photos taken with a phone usually carry their location. As they are imported they will appear here."))
            } else {
                HSplitView {
                    List(selection: Binding(get: { selected?.id }, set: { id in select(places.first { $0.id == id }) })) {
                        ForEach(grouped, id: \.country) { group in
                            Section(group.country) {
                                ForEach(group.places) { place in
                                    HStack(spacing: 6) {
                                        Text(place.title).lineLimit(1)
                                        if let admin = place.admin, admin != place.title {
                                            Text(admin).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                        Text(place.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                    .tag(place.id)
                                }
                            }
                        }
                    }
                    .frame(minWidth: 200, idealWidth: 240, maxWidth: 320)

                    VStack(spacing: 0) {
                        Map(position: $camera) {
                            ForEach(places) { place in
                                Annotation(place.title, coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)) {
                                    Button { select(place) } label: {
                                        Text(place.count.formatted())
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 7).padding(.vertical, 4)
                                            .background(selected?.id == place.id ? Color.orange : Color.accentColor, in: Capsule())
                                            .overlay(Capsule().strokeBorder(.white, lineWidth: 1.5))
                                    }
                                    .buttonStyle(.plain)
                                }
                                .annotationTitles(.hidden)
                            }
                        }
                        .frame(minHeight: 220, idealHeight: 320)

                        if selected != nil {
                            Divider()
                            PhotoCollection(assets: assets)
                                .frame(minHeight: 200)
                        }
                    }
                }
            }
        }
        .navigationTitle(selected.map { "\($0.title)" } ?? "Places")
        .navigationSubtitle(selected.map { Format.count($0.count, "photo") } ?? Format.count(places.count, "place"))
        .task(id: model.contentVersion) { await load() }
    }

    private var grouped: [(country: String, places: [PlaceCluster])] {
        Dictionary(grouping: places, by: \.country)
            .map { (country: $0.key, places: $0.value.sorted { $0.count > $1.count }) }
            .sorted { $0.places.reduce(0) { $0 + $1.count } > $1.places.reduce(0) { $0 + $1.count } }
    }

    private func select(_ place: PlaceCluster?) {
        selected = place
        guard let place, let library = model.library else { assets = []; return }
        camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
                                            span: MKCoordinateSpan(latitudeDelta: 0.35, longitudeDelta: 0.35)))
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                (try? library.assets(in: .place(country: place.country, admin: place.admin, city: place.city))) ?? []
            }.value
            if selected?.id == place.id { assets = result }
        }
    }

    private func load() async {
        guard let library = model.library else { return }
        let result = await Task.detached(priority: .userInitiated) { (try? library.placeClusters()) ?? [] }.value
        places = result
        loaded = true
        if let current = selected, let refreshed = result.first(where: { $0.id == current.id }) { selected = refreshed }
    }
}
