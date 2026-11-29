import Foundation

public struct PlaceInfo: Sendable, Equatable {
    public var city: String
    public var admin: String
    public var country: String
    public var countryCode: String
    public var distanceKm: Double
    /// County or equivalent, when GeoNames knows it ("Osceola County").
    public var county: String = ""
    /// The nearest big city, when the town itself is small ("Orlando" for Celebration).
    public var metro: String = ""
}

/// Offline reverse geocoding: the nearest named town to a coordinate.
/// Backed by GeoNames (cities with 1,000+ people), so it needs no network and has no rate limit.
public final class Gazetteer: @unchecked Sendable {
    public static let shared = Gazetteer()

    private var names: [String] = []
    private var adminIndex: [Int32] = []
    private var admins: [(admin: String, country: String, code: String, county: String)] = []
    private var bigCities: [(name: String, lat: Double, lon: Double)] = []
    private var lats: [Float] = []
    private var lons: [Float] = []
    private var grid: [Int32: [Int32]] = [:]
    private let cellsPerDegree = 4.0

    private init() {
        guard let url = Bundle.module.url(forResource: "places", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var adminLookup: [String: Int32] = [:]
        names.reserveCapacity(180_000)
        text.enumerateLines { line, _ in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 6, let lat = Float(f[4]), let lon = Float(f[5]) else { return }
            let county = f.count > 7 ? String(f[7]) : ""
            let key = "\(f[1])|\(f[2])|\(f[3])|\(county)"
            let admin: Int32
            if let existing = adminLookup[key] {
                admin = existing
            } else {
                admin = Int32(self.admins.count)
                adminLookup[key] = admin
                self.admins.append((String(f[1]), String(f[2]), String(f[3]), county))
            }
            let index = Int32(self.names.count)
            self.names.append(String(f[0]))
            self.adminIndex.append(admin)
            self.lats.append(lat)
            self.lons.append(lon)
            self.grid[self.cell(Double(lat), Double(lon)), default: []].append(index)
            if f.count > 6, let population = Int(f[6]), population >= 100_000 {
                self.bigCities.append((String(f[0]), Double(lat), Double(lon)))
            }
        }
    }

    private func cell(_ lat: Double, _ lon: Double) -> Int32 {
        let row = Int32(((lat + 90) * cellsPerDegree).rounded(.down))
        let col = Int32(((lon + 180) * cellsPerDegree).rounded(.down))
        return row * 2000 + col
    }

    public var count: Int { names.count }

    public func nearest(latitude: Double, longitude: Double, maxKm: Double = 60) -> PlaceInfo? {
        guard !names.isEmpty else { return nil }
        let row = Int32(((latitude + 90) * cellsPerDegree).rounded(.down))
        let col = Int32(((longitude + 180) * cellsPerDegree).rounded(.down))
        let columns = Int32(360 * cellsPerDegree)
        var best: (index: Int32, km: Double)?
        // Rings of cells outward until something is found; cells are ~28 km tall.
        for ring in 1...3 {
            for dr in -Int32(ring)...Int32(ring) {
                for dc in -Int32(ring)...Int32(ring) {
                    let wrapped = ((col + dc) % columns + columns) % columns
                    guard let candidates = grid[(row + dr) * 2000 + wrapped] else { continue }
                    for i in candidates {
                        let km = Geo.distanceKm(latitude, longitude, Double(lats[Int(i)]), Double(lons[Int(i)]))
                        if best == nil || km < best!.km { best = (i, km) }
                    }
                }
            }
            if let best, best.km <= Double(ring) * 20 { break }
        }
        guard let best, best.km <= maxKm else { return nil }
        let a = admins[Int(adminIndex[Int(best.index)])]
        var info = PlaceInfo(city: names[Int(best.index)], admin: a.admin, country: a.country, countryCode: a.code, distanceKm: best.km, county: a.county)
        var nearestBig: (name: String, km: Double)?
        for city in bigCities where abs(city.lat - latitude) < 0.7 && abs(city.lon - longitude) < 1.2 {
            let km = Geo.distanceKm(latitude, longitude, city.lat, city.lon)
            if km <= 60, nearestBig == nil || km < nearestBig!.km { nearestBig = (city.name, km) }
        }
        if let nearestBig, nearestBig.name != info.city { info.metro = nearestBig.name }
        return info
    }
}

public enum Geo {
    /// Great-circle distance in kilometres.
    public static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6371.0
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dp = (lat2 - lat1) * .pi / 180, dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }
}
