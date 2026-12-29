import XCTest
@testable import ReaderCore

final class SmartPlannerTests: XCTestCase {
    private let portrait = (w: 390.0, h: 844.0)
    private let landscape = (w: 844.0, h: 390.0)
    private let grid: [PanelRect] = Fixture.grid.map { PanelRect(x: $0.0, y: $0.1, width: $0.2 - $0.0, height: $0.3 - $0.1) }

    private func sure(_ panels: [PanelRect]) -> PanelAnalysis { PanelAnalysis(panels: panels, confidence: 0.9, mode: .gutters) }

    private func plan(_ analysis: PanelAnalysis?, manual: [PanelRect]? = nil, landscape: Bool = false,
                      options: SmartOptions = SmartOptions()) -> SmartPagePlan {
        let v = landscape ? self.landscape : portrait
        return SmartPlanner.plan(analysis: analysis, manual: manual, aspect: 0.66, viewWidth: v.w, viewHeight: v.h,
                                 rightToLeft: false, options: options)
    }

    func testDetectedPanelsGetFullPageBeforeAndAfter() {
        let p = plan(sure(grid))
        XCTAssertEqual(p.steps.count, 8)
        XCTAssertEqual(p.steps.first, .page); XCTAssertEqual(p.steps.last, .page)
        XCTAssertEqual(p.steps[1], .panel(0)); XCTAssertEqual(p.steps[6], .panel(5))
        XCTAssertEqual(p.source, .detected(.gutters, confidence: 0.9))
    }

    func testFullPageStopsCanBeSwitchedOff() {
        let p = plan(sure(grid), options: SmartOptions(fullPageFirst: false, fullPageLast: false))
        XCTAssertEqual(p.steps, (0..<6).map { SmartStep.panel($0) })
        let firstOnly = plan(sure(grid), options: SmartOptions(fullPageFirst: true, fullPageLast: false))
        XCTAssertEqual(firstOnly.steps.count, 7)
    }

    func testLowConfidenceNeverSendsTheCameraToGuessedPanels() {
        let guess = PanelAnalysis(panels: grid, confidence: 0.4, mode: .gutters)
        let p = plan(guess)
        XCTAssertEqual(p.steps, [.page])
        XCTAssertTrue(p.panels.isEmpty)
        XCTAssertEqual(p.source, .wholePage)
    }

    func testLowConfidenceOnALandscapePhoneWalksDownThePageInStrips() {
        let p = plan(PanelAnalysis(panels: [], confidence: 0.4, mode: .wholePage), landscape: true)
        XCTAssertGreaterThanOrEqual(p.panels.count, 3)
        XCTAssertEqual(p.steps.count, p.panels.count + 2)
        XCTAssertEqual(p.source, .fallback(.strips))
    }

    func testFallbackModeIsHonoured() {
        let halves = plan(nil, options: SmartOptions(fullPageFirst: false, fullPageLast: false, fallback: .halves))
        XCTAssertEqual(halves.panels.count, 2); XCTAssertEqual(halves.steps, [.panel(0), .panel(1)])
        let whole = plan(nil, options: SmartOptions(fallback: .wholePage), landscape: true)
        XCTAssertEqual(whole.steps, [.page])
    }

    func testManualBoxesWinOverDetection() {
        let mine = [PanelRect(x: 0.1, y: 0.1, width: 0.8, height: 0.4)]
        let p = plan(sure(grid), manual: mine)
        XCTAssertEqual(p.panels, mine); XCTAssertEqual(p.source, .manual)
        XCTAssertEqual(p.steps, [.page, .panel(0), .page])
    }

    func testBlankPagesAreSkippedUnlessAsked() {
        let blank = PanelAnalysis(panels: [], confidence: 1, mode: .blank)
        XCTAssertTrue(plan(blank).isSkipped)
        let kept = plan(blank, options: SmartOptions(skipBlankPages: false))
        XCTAssertEqual(kept.steps, [.page]); XCTAssertFalse(kept.isSkipped)
    }

    func testStepAndPanelLookups() {
        let p = plan(sure(grid))
        XCTAssertEqual(p.step(forPanel: 3), 4)
        XCTAssertEqual(p.step(forPanel: nil), 0)
        XCTAssertEqual(p.panelIndex(forStep: 4), 3)
        XCTAssertNil(p.panelIndex(forStep: 0))
        XCTAssertEqual(p.step(forPanel: 99), 0, "an unknown panel falls back to the whole page")
    }

    func testMissingAnalysisFallsBack() {
        XCTAssertEqual(plan(nil).steps, [.page])
    }
}

final class SmartPositionTests: XCTestCase {
    func testRoundTrip() throws {
        let saved = SmartPosition(page: 12, panel: 3, rightToLeft: true, movedBackward: true)
        let again = try JSONDecoder().decode(SmartPosition.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(again, saved)
    }

    func testPanelNumbersOnlyCountInTheSameDirection() {
        let saved = SmartPosition(page: 4, panel: 2, rightToLeft: true)
        XCTAssertEqual(saved.panelToResume(rightToLeft: true), 2)
        XCTAssertNil(saved.panelToResume(rightToLeft: false))
    }

    func testOverrideRoundTrip() throws {
        let box = PanelOverride(page: 2, panels: [PanelRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)])
        let again = try JSONDecoder().decode(PanelOverride.self, from: JSONEncoder().encode(box))
        XCTAssertEqual(again, box)
    }
}
