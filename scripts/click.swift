// Clicks at, or just moves the pointer to, a screen point (test helper):
//   click <left|right|move> <x> <y>   (points, origin top-left of the main display)
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count >= 4, let x = Double(args[2]), let y = Double(args[3]) else { fatalError("usage: click <left|right> <x> <y>") }
let right = args[1] == "right"
let point = CGPoint(x: x, y: y)
let source = CGEventSource(stateID: .hidSystemState)
let button: CGMouseButton = right ? .right : .left
CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
usleep(150_000)
if args[1] == "move" {
    // Nudge once more so hover tracking sees movement inside the target, then stop.
    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x + 2, y: y + 2), mouseButton: .left)?.post(tap: .cghidEventTap)
    exit(0)
}
CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseDown : .leftMouseDown, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
usleep(80_000)
CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
