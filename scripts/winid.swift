// Prints the window numbers of Keepsake's windows, largest first (test helper for scripts/shot.sh).
import CoreGraphics
import Foundation
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
var found: [(Int, Double)] = []
let owner = ProcessInfo.processInfo.environment["KEEPSAKE_PROCESS"] ?? "Keepsake"   // "KeepsakeTest" for the test copy
for w in list where (w[kCGWindowOwnerName as String] as? String) == owner {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let width = b["Width"] as? Double ?? 0, height = b["Height"] as? Double ?? 0
    if height > 300, width > 300 { found.append((w[kCGWindowNumber as String] as? Int ?? 0, width * height)) }
}
for item in found.sorted(by: { $0.1 > $1.1 }) { print(item.0) }
