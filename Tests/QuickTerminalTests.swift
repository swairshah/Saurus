import Foundation
import Testing

@testable import Saurus

@Test func quickTerminalPinsToAllFourScreenEdges() {
  let screen = CGRect(x: -1920, y: 64, width: 1920, height: 1000)
  for edge in ["top", "left", "bottom", "right"] {
    let rect = QuickPlacement(edge: edge, width: 40, height: 47).frame(in: screen)
    #expect(screen.contains(rect))
    #expect(rect.size == CGSize(width: 768, height: 470))
    if edge == "left" { #expect(rect.minX == screen.minX) }
    if edge == "right" { #expect(rect.maxX == screen.maxX) }
    if edge == "bottom" { #expect(rect.minY == screen.minY) }
    if edge == "top" { #expect(rect.maxY == screen.maxY) }
    if ["top", "bottom"].contains(edge) {
      #expect(rect.midX == screen.midX)
    } else {
      #expect(rect.midY == screen.midY)
    }
  }
}

@Test func quickTerminalFitsSmallDisplays() {
  let screen = CGRect(x: 0, y: 1200, width: 268, height: 118)
  #expect(QuickPlacement(edge: "left", width: 15, height: 15).frame(in: screen) == screen)
  let other = CGRect(x: -1365, y: -710, width: 1365, height: 710)
  #expect(QuickPlacement(edge: "right", width: 110, height: 125).frame(in: other) == other)
  let panel = QuickPlacement(edge: "top", width: 15, height: 15).frame(in: other)
  #expect(panel.width >= 300 && panel.height >= 155)
  #expect(other.contains(panel))
}
