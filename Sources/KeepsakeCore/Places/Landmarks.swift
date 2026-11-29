import Foundation

/// A well-known place worth naming more precisely than its nearest town.
public struct Landmark: Sendable {
    public var name: String
    /// The bigger thing it belongs to ("Walt Disney World"), if any.
    public var group: String?
    public var latitude: Double
    public var longitude: Double
    public var radiusMeters: Double
    /// Extra words people search by ("wdw", "disneyworld").
    public var keywords: String

    init(_ name: String, group: String? = nil, _ latitude: Double, _ longitude: Double, radius: Double, keywords: String = "") {
        self.name = name
        self.group = group
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radius
        self.keywords = keywords
    }

    public var displayName: String {
        if let group, group != name { return "\(name), \(group)" }
        return name
    }
}

/// A short built-in list of landmarks. Coordinates are approximate centres with generous radii;
/// anything not here is still found by town, by folder name, or by a place the user names.
public enum Landmarks {
    public static let all: [Landmark] = [
        // Walt Disney World
        Landmark("Magic Kingdom", group: "Walt Disney World", 28.4177, -81.5812, radius: 900, keywords: "disney disneyworld wdw orlando theme park"),
        Landmark("EPCOT", group: "Walt Disney World", 28.3747, -81.5494, radius: 900, keywords: "disney disneyworld wdw orlando theme park"),
        Landmark("Hollywood Studios", group: "Walt Disney World", 28.3575, -81.5583, radius: 600, keywords: "disney disneyworld wdw mgm orlando theme park"),
        Landmark("Animal Kingdom", group: "Walt Disney World", 28.3597, -81.5913, radius: 1000, keywords: "disney disneyworld wdw orlando theme park"),
        Landmark("Disney Springs", group: "Walt Disney World", 28.3702, -81.5210, radius: 600, keywords: "disney disneyworld wdw downtown disney orlando"),
        Landmark("Walt Disney World", 28.3852, -81.5639, radius: 7500, keywords: "disney disneyworld wdw orlando resort"),
        // Disneyland
        Landmark("Disneyland Park", group: "Disneyland Resort", 33.8121, -117.9190, radius: 500, keywords: "disney anaheim theme park"),
        Landmark("Disney California Adventure", group: "Disneyland Resort", 33.8061, -117.9209, radius: 450, keywords: "disney disneyland anaheim theme park"),
        Landmark("Disneyland Resort", 33.8090, -117.9190, radius: 1300, keywords: "disney disneyland anaheim"),
        // Orlando and Florida
        Landmark("Universal Studios Florida", group: "Universal Orlando", 28.4752, -81.4664, radius: 600, keywords: "universal orlando theme park"),
        Landmark("Islands of Adventure", group: "Universal Orlando", 28.4711, -81.4716, radius: 550, keywords: "universal orlando harry potter theme park"),
        Landmark("Universal Orlando", 28.4743, -81.4678, radius: 1900, keywords: "universal studios orlando theme park"),
        Landmark("SeaWorld Orlando", 28.4114, -81.4617, radius: 750, keywords: "sea world theme park"),
        Landmark("Kennedy Space Center", 28.5233, -80.6819, radius: 1200, keywords: "nasa cape canaveral space"),
        Landmark("Busch Gardens Tampa", 28.0372, -82.4194, radius: 800, keywords: "theme park"),
        Landmark("LEGOLAND Florida", 27.9889, -81.6899, radius: 700, keywords: "lego theme park"),
        // Mid-Atlantic
        Landmark("National Mall", 38.8895, -77.0353, radius: 1700, keywords: "washington dc monument lincoln memorial smithsonian capitol"),
        Landmark("The White House", 38.8977, -77.0365, radius: 250, keywords: "washington dc"),
        Landmark("National Zoo", 38.9296, -77.0498, radius: 550, keywords: "smithsonian zoo washington dc"),
        Landmark("Arlington National Cemetery", 38.8783, -77.0687, radius: 800, keywords: "arlington"),
        Landmark("Mount Vernon", 38.7080, -77.0861, radius: 600, keywords: "george washington estate"),
        Landmark("Udvar-Hazy Center", 38.9109, -77.4441, radius: 500, keywords: "air and space museum smithsonian dulles"),
        Landmark("Busch Gardens Williamsburg", 37.2360, -76.6460, radius: 800, keywords: "theme park"),
        Landmark("Colonial Williamsburg", 37.2707, -76.7075, radius: 900, keywords: "williamsburg"),
        Landmark("Kings Dominion", 37.8400, -77.4450, radius: 800, keywords: "theme park"),
        Landmark("Hersheypark", 40.2888, -76.6547, radius: 800, keywords: "hershey park theme park chocolate"),
        Landmark("Six Flags America", 38.9060, -76.7716, radius: 700, keywords: "theme park"),
        Landmark("Baltimore Inner Harbor", 39.2858, -76.6131, radius: 700, keywords: "aquarium baltimore"),
        Landmark("Ocean City Boardwalk", 38.3365, -75.0849, radius: 1800, keywords: "ocean city maryland beach"),
        Landmark("Virginia Beach Oceanfront", 36.8529, -75.9780, radius: 2500, keywords: "beach boardwalk"),
        // Rest of the US
        Landmark("Statue of Liberty", 40.6892, -74.0445, radius: 400, keywords: "new york liberty island"),
        Landmark("Times Square", 40.7580, -73.9855, radius: 350, keywords: "new york broadway"),
        Landmark("Central Park", 40.7829, -73.9654, radius: 1900, keywords: "new york"),
        Landmark("Niagara Falls", 43.0828, -79.0742, radius: 1800, keywords: "waterfall"),
        Landmark("Cedar Point", 41.4822, -82.6835, radius: 900, keywords: "theme park sandusky"),
        Landmark("Gateway Arch", 38.6247, -90.1848, radius: 500, keywords: "st louis"),
        Landmark("Mount Rushmore", 43.8791, -103.4591, radius: 1200, keywords: "south dakota"),
        Landmark("Grand Canyon", 36.0544, -112.1401, radius: 16000, keywords: "arizona national park"),
        Landmark("Yellowstone", 44.6000, -110.5000, radius: 45000, keywords: "national park old faithful"),
        Landmark("Las Vegas Strip", 36.1147, -115.1728, radius: 2800, keywords: "vegas"),
        Landmark("Golden Gate Bridge", 37.8199, -122.4783, radius: 1300, keywords: "san francisco"),
        Landmark("Space Needle", 47.6205, -122.3493, radius: 350, keywords: "seattle"),
        Landmark("Universal Studios Hollywood", 34.1381, -118.3534, radius: 700, keywords: "theme park los angeles"),
        // Abroad
        Landmark("Eiffel Tower", 48.8584, 2.2945, radius: 450, keywords: "paris"),
        Landmark("Disneyland Paris", 48.8722, 2.7758, radius: 1100, keywords: "disney theme park"),
        Landmark("Colosseum", 41.8902, 12.4922, radius: 350, keywords: "rome coliseum"),
        Landmark("Vatican City", 41.9029, 12.4534, radius: 500, keywords: "rome st peters"),
        Landmark("Big Ben", 51.5007, -0.1246, radius: 400, keywords: "london westminster parliament"),
        Landmark("Tower of London", 51.5081, -0.0759, radius: 400, keywords: "tower bridge"),
    ]

    /// Every landmark containing the point, most specific (smallest) first.
    public static func containing(latitude: Double, longitude: Double) -> [Landmark] {
        all.filter { Geo.distanceKm(latitude, longitude, $0.latitude, $0.longitude) * 1000 <= $0.radiusMeters }
            .sorted { $0.radiusMeters < $1.radiusMeters }
    }
}

/// Everything known offline about a coordinate.
public struct ResolvedPlace: Sendable {
    public var city: String?
    public var admin: String?
    public var country: String?
    public var placeName: String?

    public static func resolve(latitude: Double, longitude: Double) -> ResolvedPlace {
        var place = ResolvedPlace()
        if let town = Gazetteer.shared.nearest(latitude: latitude, longitude: longitude) {
            place.city = town.city
            place.admin = town.admin.isEmpty ? nil : town.admin
            place.country = town.country
        }
        place.placeName = Landmarks.containing(latitude: latitude, longitude: longitude).first?.displayName
        return place
    }
}
