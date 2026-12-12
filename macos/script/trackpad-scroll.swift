// Trackpad scrolls for ScrollSelfTest (see macos/Folio/Reader/ScrollSelfTest.swift). Start it, then Folio with
//   -FolioPreviewOpenReader <title> -FolioScrollSelfTest <log>
//   swift script/trackpad-scroll.swift <log>
// Two-finger swipes, down/up then right/left, to the process named in the last SCROLL line, until DONE.
// As a trackpad sends them: a gesture event beside each scroll event.
import CoreGraphics
import Foundation
let log = CommandLine.arguments[1]
func text() -> String { (try? String(contentsOfFile: log, encoding: .utf8)) ?? "" }
func target() -> [Int] { let last = text().split(separator: "\n").last { $0.hasPrefix("SCROLL") || $0 == "PAUSE" }; if last == "PAUSE" { return [] }; return text().split(separator: "\n").last { $0.hasPrefix("SCROLL") }?.split(separator: " ").dropFirst().compactMap { Int($0) } ?? [] }
func place(_ e: CGEvent, _ t: [Int]) {
  e.location = CGPoint(x: t[1], y: t[2])
  for field in [CGEventField.mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, CGEventField(rawValue: 51)!] { e.setIntegerValueField(field, value: Int64(t[3])) }
  typealias Place = @convention(c) (CGEvent, CGPoint) -> Void
  if let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") { unsafeBitCast(f, to: Place.self)(e, CGPoint(x: t[4], y: t[5])) }
}
func post(_ dx: Int32, _ dy: Int32, phase: Int64, to t: [Int]) {
  guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
  e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
  e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
  place(e, t); e.postToPid(pid_t(t[0]))
  if let g = CGEvent(source: nil) {
    g.type = CGEventType(rawValue: 29)!
    g.setIntegerValueField(CGEventField(rawValue: 110)!, value: 6)
    g.setDoubleValueField(CGEventField(rawValue: 113)!, value: Double(dx))
    g.setDoubleValueField(CGEventField(rawValue: 119)!, value: Double(dy))
    g.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)
    place(g, t); g.postToPid(pid_t(t[0]))
  }
}
var n = 0, rested = ""
while !text().contains("DONE") {
  // REST: two fingers put down (mayBegin) and lifted only once the window they were over has gone.
  let last = text().split(separator: "\n").last { $0.hasPrefix("SCROLL") || $0 == "PAUSE" || $0.hasPrefix("REST") }.map(String.init) ?? ""
  if last.hasPrefix("REST") {
    let t = last.split(separator: " ").dropFirst().compactMap { Int($0) }
    if rested != last { rested = last; post(0, 0, phase: 128, to: t) }
    usleep(50_000)
    if text().contains("sheet gone") { post(0, 0, phase: 8, to: t) }
    continue
  }
  let t = target()
  guard t.count > 5 else { usleep(200_000); continue }
  if kill(pid_t(t[0]), 0) != 0 { break }
  let d: Int32 = n % 2 == 0 ? -20 : 20, across = n % 4 > 1; n += 1
  let dx = across ? d : 0, dy = across ? 0 : d
  post(dx, dy, phase: 1, to: t); usleep(16_000)
  for _ in 0..<25 { post(dx, dy, phase: 2, to: t); usleep(16_000) }
  post(0, 0, phase: 4, to: t); usleep(80_000)
}
