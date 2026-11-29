import Foundation

/// What a typed search means, once understood.
public struct ParsedQuery: Sendable {
    /// People who must all be in the photo.
    public var people: [Person] = []
    /// Things the photo must match (place, content, folder name…). All must hold.
    public var terms: [Term] = []
    /// Earliest and latest wall-clock time, either may be open.
    public var from: Double?
    public var until: Double?
    /// Months of the year (1–12), when a month or season was named without a year.
    public var months: Set<Int> = []
    public var mediaType: MediaType?
    public var favoritesOnly = false
    /// Only photos where the named people are the only faces.
    public var alone = false
    /// Only photos with several faces.
    public var groupOnly = false

    public struct Term: Sendable, Hashable {
        /// The words as the user typed them ("disney world").
        public var phrase: String
        /// Full-text expression that finds it.
        public var expression: String
    }

    public var isEmpty: Bool {
        people.isEmpty && terms.isEmpty && from == nil && until == nil && months.isEmpty && mediaType == nil && !favoritesOnly && !groupOnly
    }

    /// Short labels describing how the search was understood, for showing back to the user.
    public var chips: [String] {
        var chips = people.map { "👤 \($0.name)" }
        if alone { chips.append("alone") }
        if groupOnly { chips.append("group photos") }
        chips += terms.map { "🔎 \($0.phrase)" }
        let day = WallClock.formatter("MMM d, yyyy")
        switch (from, until) {
        case let (from?, until?):
            let a = WallClock.components(from), b = WallClock.components(until - 1)
            if a.year == b.year, a.month == 1, a.day == 1, b.month == 12, b.day == 31 { chips.append("📅 \(a.year)") }
            else if a.month == 1, a.day == 1, b.month == 12, b.day == 31 { chips.append("📅 \(a.year)–\(b.year)") }
            else { chips.append("📅 \(day.string(from: Date(timeIntervalSince1970: from))) – \(day.string(from: Date(timeIntervalSince1970: until - 1)))") }
        case let (from?, nil): chips.append("📅 from \(WallClock.components(from).year)")
        case let (nil, until?): chips.append("📅 before \(WallClock.components(until).year)")
        default: break
        }
        if !months.isEmpty {
            let names = WallClock.formatter("MMM").shortMonthSymbols ?? []
            chips.append("📅 " + months.sorted().compactMap { names.indices.contains($0 - 1) ? names[$0 - 1] : nil }.joined(separator: ", "))
        }
        if mediaType == .video { chips.append("🎬 videos") }
        if favoritesOnly { chips.append("♥ favorites") }
        return chips
    }
}

/// Turns "find me pictures of Emma at Disney World in 2015" into people, place, date and content filters.
/// Runs entirely on the Mac; it is a small grammar, not a language model.
public enum QueryParser {
    static let stopwords: Set<String> = [
        "find", "me", "give", "show", "get", "all", "any", "the", "a", "an", "of", "with", "and", "in", "at", "on", "from", "near", "by",
        "our", "my", "we", "us", "were", "was", "where", "when", "that", "have", "has", "who", "is", "are", "to", "for", "some", "both",
        "please", "i", "want", "see", "look", "looking", "search", "picture", "pictures", "photo", "photos", "pic", "pics", "image", "images",
        "shot", "shots", "taken", "together", "during", "around", "there", "them", "they", "it", "one", "ones", "which", "do", "you", "can",
        "every", "each", "her", "his", "their", "she", "he", "while", "being", "like", "also", "plus", "need", "up", "pull", "bring",
    ]

    static let monthNames: [String: Int] = [
        "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4, "may": 5, "june": 6, "jun": 6,
        "july": 7, "jul": 7, "august": 8, "aug": 8, "september": 9, "sep": 9, "sept": 9, "october": 10, "oct": 10,
        "november": 11, "nov": 11, "december": 12, "dec": 12,
    ]

    static let seasons: [String: [Int]] = [
        "spring": [3, 4, 5], "summer": [6, 7, 8], "fall": [9, 10, 11], "autumn": [9, 10, 11], "winter": [12, 1, 2],
    ]

    /// Everyday words mapped to what the image classifier and the place index actually call things.
    /// Each entry is a list of alternatives; a trailing * means "starts with".
    static let concepts: [String: [String]] = [
        "beach": ["beach*", "shore", "sandcastle", "sand", "seashell", "boardwalk"],
        "ocean": ["ocean", "shore", "beach", "sea"],
        "pool": ["pool", "swimming", "jacuzzi"],
        "swimming": ["swimming", "pool", "snorkeling", "swimsuit"],
        "snow": ["snow*", "sledding", "skiing", "blizzard", "winter sport", "ice skating"],
        "skiing": ["skiing", "ski*", "snowboarding", "chairlift"],
        "christmas": ["christmas*", "xmas", "santa claus", "candy cane", "gingerbread"],
        "halloween": ["halloween", "jack o lantern", "costume", "pumpkin"],
        "easter": ["easter*"],
        "thanksgiving": ["thanksgiving"],
        "birthday": ["birthday*", "bday", "cake", "cupcake"],
        "party": ["party", "celebration", "birthday*", "balloon"],
        "wedding": ["wedding*", "bride", "groom", "bridesmaid"],
        "graduation": ["graduation", "grad", "commencement"],
        "prom": ["prom", "homecoming", "gown", "tuxedo"],
        "homecoming": ["homecoming"],
        "zoo": ["zoo", "safari"],
        "aquarium": ["aquarium", "fishtank"],
        "theme park": ["amusement park", "rollercoaster", "ferris wheel", "carousel", "fairground", "carnival", "theme park"],
        "amusement park": ["amusement park", "rollercoaster", "ferris wheel", "carousel", "fairground", "carnival", "theme park"],
        "roller coaster": ["rollercoaster"],
        "fireworks": ["fireworks", "pyrotechnics", "sparkler", "firecracker"],
        "sunset": ["sunset*"],
        "sunrise": ["sunset sunrise", "sunrise"],
        "mountains": ["mountain*", "hill", "canyon", "cliff"],
        "mountain": ["mountain*", "hill", "canyon", "cliff"],
        "hiking": ["hiking", "trail", "hike*"],
        "camping": ["camping", "tent", "camp*"],
        "lake": ["lake*"],
        "river": ["river", "creek", "rafting", "kayak", "canoe"],
        "boat": ["boat*", "sailboat", "watercraft", "yacht", "cruise ship", "speedboat"],
        "cruise": ["cruise*"],
        "dog": ["dog*", "canine", "puppy"],
        "puppy": ["puppy", "dog", "canine"],
        "cat": ["cat", "cats", "feline", "kitten"],
        "baby": ["baby", "babies", "crib", "stroller", "high chair"],
        "kids": ["child", "kids", "playground"],
        "food": ["food", "restaurant", "dessert", "dinner", "lunch", "breakfast"],
        "dinner": ["dinner", "restaurant", "dining room", "food"],
        "restaurant": ["restaurant", "dining"],
        "car": ["car", "cars", "automobile", "suv", "convertible"],
        "plane": ["airplane", "aircraft", "airport", "plane"],
        "airport": ["airport", "airplane"],
        "school": ["school", "classroom", "graduation"],
        "soccer": ["soccer"],
        "football": ["football"],
        "baseball": ["baseball", "softball"],
        "basketball": ["basketball"],
        "dance": ["dancing", "dance*", "ballet", "recital"],
        "concert": ["concert", "performance", "orchestra", "singer"],
        "garden": ["garden", "flower", "blossom"],
        "flowers": ["flower*", "bouquet", "blossom"],
        "screenshots": ["screenshot"],
        "screenshot": ["screenshot"],
        "documents": ["document", "receipt", "printed page", "handwriting"],
        "selfie": ["selfie"],
        // places
        "disney world": ["disney world", "disneyworld", "wdw", "magic kingdom", "epcot", "animal kingdom", "hollywood studios", "paths:disney", "paths:photopass*"],
        "disneyworld": ["disney world", "disneyworld", "wdw", "magic kingdom", "epcot", "animal kingdom", "hollywood studios", "paths:disney", "paths:photopass*"],
        "walt disney world": ["disney world", "disneyworld", "wdw", "magic kingdom", "epcot", "animal kingdom", "hollywood studios", "paths:disney", "paths:photopass*"],
        "disney": ["disney*", "wdw", "magic kingdom", "epcot", "paths:photopass*"],
        "disneyland": ["disneyland*", "california adventure"],
        "universal": ["universal*", "islands of adventure"],
        "universal studios": ["universal*", "islands of adventure"],
        "dc": ["washington", "district of columbia", "national mall", "dc"],
        "washington dc": ["washington", "district of columbia", "national mall"],
        "nyc": ["new york", "nyc", "manhattan"],
        "new york city": ["new york", "nyc", "manhattan"],
        "vegas": ["las vegas", "vegas"],
        "home": ["home", "house"],
    ]

    static func tokenize(_ text: String) -> [String] {
        let lowered = text.lowercased().replacingOccurrences(of: "’", with: "'")
        var words: [String] = []
        var current = ""
        for ch in lowered {
            if ch.isLetter || ch.isNumber || (ch == "'" && !current.isEmpty) {
                current.append(ch)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.map { word in
            var w = word
            if w.hasSuffix("'s") { w.removeLast(2) }
            return w.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
        }.filter { !$0.isEmpty }
    }

    public static func parse(_ text: String, people: [Person], now: Date = Date()) -> ParsedQuery {
        var query = ParsedQuery()
        let words = tokenize(text)
        var used = [Bool](repeating: false, count: words.count)

        // 1. People: longest names first, so "Mary Ann" wins over "Mary".
        var variants: [(words: [String], person: Person)] = []
        for person in people {
            for name in person.searchNames {
                let parts = tokenize(name)
                if !parts.isEmpty { variants.append((parts, person)) }
            }
        }
        variants.sort { $0.words.count > $1.words.count }
        for variant in variants {
            let n = variant.words.count
            guard n <= words.count else { continue }
            for start in 0...(words.count - n) where !used[start..<(start + n)].contains(true) && Array(words[start..<(start + n)]) == variant.words {
                for i in start..<(start + n) { used[i] = true }
                if !query.people.contains(where: { $0.id == variant.person.id }) { query.people.append(variant.person) }
            }
        }

        // 2. Dates.
        func year(_ i: Int) -> Int? {
            guard words.indices.contains(i), !used[i], words[i].count == 4, let y = Int(words[i]), y >= 1900, y <= 2100 else { return nil }
            return y
        }
        func word(_ i: Int) -> String? { words.indices.contains(i) && !used[i] ? words[i] : nil }
        let currentYear = WallClock.calendar.component(.year, from: now)

        for i in words.indices where !used[i] {
            if let y = year(i) {
                // ranges: "2015 to 2018", "between 2015 and 2018", "2015-2018"
                var endIndex: Int?
                if let y2 = year(i + 1), y2 >= y { endIndex = i + 1; _ = y2 }
                else if let joiner = word(i + 1), ["to", "and", "through", "thru", "until"].contains(joiner), let y2 = year(i + 2), y2 >= y { endIndex = i + 2 }
                if let endIndex, let y2 = year(endIndex) {
                    query.from = WallClock.make(year: y, hour: 0)
                    query.until = WallClock.make(year: y2 + 1, hour: 0)
                    for j in i...endIndex { used[j] = true }
                    if let lead = word(i - 1), ["between", "from"].contains(lead) { used[i - 1] = true }
                    continue
                }
                used[i] = true
                if let previous = word(i - 1) {
                    if let month = monthNames[previous] {
                        used[i - 1] = true
                        query.from = WallClock.make(year: y, month: month, hour: 0)
                        query.until = month == 12 ? WallClock.make(year: y + 1, hour: 0) : WallClock.make(year: y, month: month + 1, hour: 0)
                        continue
                    }
                    if let season = seasons[previous] {
                        used[i - 1] = true
                        let first = season[0]
                        query.from = WallClock.make(year: y, month: first, hour: 0)
                        let endMonth = first + 3
                        query.until = endMonth > 12 ? WallClock.make(year: y + 1, month: endMonth - 12, hour: 0) : WallClock.make(year: y, month: endMonth, hour: 0)
                        continue
                    }
                    if ["before", "until"].contains(previous) {
                        used[i - 1] = true
                        query.until = WallClock.make(year: y, hour: 0)
                        continue
                    }
                    if previous == "after" {
                        used[i - 1] = true
                        query.from = WallClock.make(year: y + 1, hour: 0)
                        continue
                    }
                    if previous == "since" {
                        used[i - 1] = true
                        query.from = WallClock.make(year: y, hour: 0)
                        continue
                    }
                }
                query.from = WallClock.make(year: y, hour: 0)
                query.until = WallClock.make(year: y + 1, hour: 0)
            }
        }
        for i in words.indices where !used[i] {
            let w = words[i]
            if (w == "last" || w == "this"), word(i + 1) == "year" {
                let y = w == "last" ? currentYear - 1 : currentYear
                query.from = WallClock.make(year: y, hour: 0)
                query.until = WallClock.make(year: y + 1, hour: 0)
                used[i] = true; used[i + 1] = true
            } else if let month = monthNames[w] {
                // "may" and "march" are also ordinary words; require a cue.
                let ambiguous = w == "may" || w == "march" || w == "mar"
                let cued = ["in", "during", "every", "each"].contains(words.indices.contains(i - 1) ? words[i - 1] : "")
                if !ambiguous || cued {
                    query.months.insert(month)
                    used[i] = true
                }
            } else if let season = seasons[w], w != "fall" || ["in", "during", "every", "each", "last"].contains(words.indices.contains(i - 1) ? words[i - 1] : "") || words.count <= 3 {
                query.months.formUnion(season)
                used[i] = true
            }
        }

        // 3. Age: "when Emma was 5", "age 5", "5 years old" — needs a birth date.
        if let subject = query.people.first(where: { $0.birthTime != nil }), let birth = subject.birthTime {
            for i in words.indices where !used[i] {
                guard let age = Int(words[i]), age >= 0, age <= 110 else { continue }
                let before = words.indices.contains(i - 1) ? words[i - 1] : ""
                let after = words.indices.contains(i + 1) ? words[i + 1] : ""
                let isAge = ["age", "aged", "was", "turned", "turning"].contains(before) || ["years", "year", "yo", "yrs"].contains(after)
                guard isAge else { continue }
                let b = WallClock.components(birth)
                query.from = WallClock.make(year: b.year + age, month: b.month, day: min(b.day, 28), hour: 0)
                query.until = WallClock.make(year: b.year + age + 1, month: b.month, day: min(b.day, 28), hour: 0)
                used[i] = true
                if ["age", "aged", "turned", "turning"].contains(before) { used[i - 1] = true }
                if ["years", "year", "yo", "yrs"].contains(after) {
                    used[i + 1] = true
                    if words.indices.contains(i + 2), words[i + 2] == "old" { used[i + 2] = true }
                }
            }
        }

        // 4. Flags.
        for i in words.indices where !used[i] {
            switch words[i] {
            case "video", "videos", "movie", "movies", "clip", "clips":
                query.mediaType = .video; used[i] = true
            case "favorite", "favorites", "favourite", "favourites", "starred":
                query.favoritesOnly = true; used[i] = true
            case "alone", "solo", "only", "just":
                if !query.people.isEmpty { query.alone = true; used[i] = true }
            case "himself", "herself", "themselves":
                if !query.people.isEmpty { query.alone = true }
                used[i] = true
            case "group", "everyone", "everybody":
                query.groupOnly = true; used[i] = true
            default: break
            }
        }

        // 5. Whatever is left describes the place or the picture. Stop words split it into phrases.
        var phrases: [[String]] = []
        var current: [String] = []
        for i in words.indices {
            if used[i] || stopwords.contains(words[i]) {
                if !current.isEmpty { phrases.append(current); current = [] }
            } else {
                current.append(words[i])
            }
        }
        if !current.isEmpty { phrases.append(current) }

        for phrase in phrases {
            var i = 0
            while i < phrase.count {
                // Longest known concept first: "walt disney world" before "disney".
                var matched = false
                for length in stride(from: min(3, phrase.count - i), through: 1, by: -1) {
                    let candidate = phrase[i..<(i + length)].joined(separator: " ")
                    if let alternatives = concepts[candidate] {
                        query.terms.append(.init(phrase: candidate, expression: expression(alternatives)))
                        i += length
                        matched = true
                        break
                    }
                }
                if matched { continue }
                // An unknown multi-word phrase after a preposition is most likely one place name ("ocean city", "virginia beach").
                let token = phrase[i]
                query.terms.append(.init(phrase: token, expression: expression([token, token + "*"])))
                i += 1
            }
        }
        return query
    }

    /// Builds a full-text expression matching any of the alternatives.
    static func expression(_ alternatives: [String]) -> String {
        alternatives.map { alt -> String in
            var text = alt
            var column = ""
            if let colon = text.firstIndex(of: ":"), !text[..<colon].contains(" ") {
                column = String(text[..<colon]) + " : "
                text = String(text[text.index(after: colon)...])
            }
            let prefix = text.hasSuffix("*")
            if prefix { text.removeLast() }
            let quoted = "\"" + text.replacingOccurrences(of: "\"", with: "") + "\""
            return column + quoted + (prefix && text.count >= 3 ? "*" : "")
        }.joined(separator: " OR ")
    }
}
