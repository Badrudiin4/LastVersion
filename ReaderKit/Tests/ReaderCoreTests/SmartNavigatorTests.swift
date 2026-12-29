import XCTest
@testable import ReaderCore

final class SmartNavigatorTests: XCTestCase {
    /// Step counts by page; a missing page means "not analysed yet".
    private func counts(_ table: [Int: Int]) -> (Int) -> Int? { { table[$0] } }

    func testStepsWithinAPage() {
        var nav = SmartNavigator(pageCount: 3)
        let plans = counts([0: 4, 1: 4, 2: 4])
        XCTAssertEqual(nav.move(1, stepCount: plans), .focus(page: 0, step: 1))
        XCTAssertEqual(nav.move(1, stepCount: plans), .focus(page: 0, step: 2))
        XCTAssertEqual(nav.move(-1, stepCount: plans), .focus(page: 0, step: 1))
        XCTAssertEqual(nav.step, 1)
    }

    func testRunningOffTheEndTurnsToTheNextPageAtItsFirstStep() {
        var nav = SmartNavigator(pageCount: 3, page: 0, step: 3)
        let plans = counts([0: 4, 1: 5, 2: 4])
        XCTAssertEqual(nav.move(1, stepCount: plans), .turn(to: 1, entry: .first))
        XCTAssertEqual(nav.page, 1); XCTAssertEqual(nav.step, 0)
    }

    func testGoingBackFromTheFirstStepLandsOnTheLastStepOfThePreviousPage() {
        var nav = SmartNavigator(pageCount: 3, page: 1, step: 0)
        let plans = counts([0: 4, 1: 5, 2: 4])
        XCTAssertEqual(nav.move(-1, stepCount: plans), .turn(to: 0, entry: .last))
        XCTAssertEqual(nav.page, 0); XCTAssertEqual(nav.step, 3)
    }

    func testEdgesOfTheChapterReportInsteadOfMoving() {
        var first = SmartNavigator(pageCount: 2, page: 0, step: 0)
        XCTAssertEqual(first.move(-1, stepCount: counts([0: 3, 1: 3])), .edge(direction: -1))
        XCTAssertEqual(first.page, 0); XCTAssertEqual(first.step, 0)
        var last = SmartNavigator(pageCount: 2, page: 1, step: 2)
        XCTAssertEqual(last.move(1, stepCount: counts([0: 3, 1: 3])), .edge(direction: 1))
        XCTAssertEqual(last.page, 1); XCTAssertEqual(last.step, 2)
    }

    func testUnknownPlanAsksForItInsteadOfGuessing() {
        var nav = SmartNavigator(pageCount: 3)
        XCTAssertEqual(nav.move(1, stepCount: counts([:])), .waitForPlan(page: 0))
        XCTAssertEqual(nav.step, 0, "nothing moved")
        // The plan arrives; the same tap can now be answered.
        XCTAssertEqual(nav.move(1, stepCount: counts([0: 3])), .focus(page: 0, step: 1))
    }

    func testAStepNeverCarriesOverToAnotherPage() {
        // The regression: tapping again before the next page was analysed must not use the old page's step.
        var nav = SmartNavigator(pageCount: 3, page: 0, step: 2)
        XCTAssertEqual(nav.move(1, stepCount: counts([0: 3])), .turn(to: 1, entry: .first))
        XCTAssertEqual(nav.page, 1)
        XCTAssertEqual(nav.move(1, stepCount: counts([0: 3])), .waitForPlan(page: 1))
        XCTAssertEqual(nav.page, 1); XCTAssertEqual(nav.step, 0)
        XCTAssertEqual(nav.planArrived(forPage: 1, stepCount: 4), 0)
        XCTAssertEqual(nav.move(1, stepCount: counts([0: 3, 1: 4])), .focus(page: 1, step: 1))
    }

    func testAPlanForAnotherPageIsIgnored() {
        var nav = SmartNavigator(pageCount: 3, page: 2, step: 0)
        XCTAssertNil(nav.planArrived(forPage: 1, stepCount: 5))
        XCTAssertEqual(nav.page, 2); XCTAssertEqual(nav.step, 0)
    }

    func testLandingBySwipeStartsAtTheFirstStepOnceThePlanIsKnown() {
        var nav = SmartNavigator(pageCount: 5, page: 0, step: 2)
        nav.land(on: 3)
        XCTAssertEqual(nav.planArrived(forPage: 3, stepCount: 6), 0)
        var back = SmartNavigator(pageCount: 5)
        back.land(on: 2, entry: .last)
        XCTAssertEqual(back.planArrived(forPage: 2, stepCount: 6), 5)
    }

    func testBlankPagesAreSkippedInBothDirections() {
        var forward = SmartNavigator(pageCount: 5, page: 0, step: 2)
        let plans = counts([0: 3, 1: 0, 2: 0, 3: 4, 4: 4])
        XCTAssertEqual(forward.move(1, stepCount: plans), .turn(to: 3, entry: .first))
        XCTAssertEqual(forward.page, 3); XCTAssertEqual(forward.step, 0)
        var backward = SmartNavigator(pageCount: 5, page: 3, step: 0)
        XCTAssertEqual(backward.move(-1, stepCount: plans), .turn(to: 0, entry: .last))
        XCTAssertEqual(backward.page, 0); XCTAssertEqual(backward.step, 2)
    }

    func testABlankPageDiscoveredAfterLandingIsPassedOver() {
        var nav = SmartNavigator(pageCount: 4, page: 0, step: 1)
        XCTAssertEqual(nav.move(1, stepCount: counts([0: 2])), .turn(to: 1, entry: .first))
        // Page 1 turns out to be blank (zero steps): the next tap carries on in the same direction.
        nav.planArrived(forPage: 1, stepCount: 0)
        XCTAssertEqual(nav.move(nav.lastDirection, stepCount: counts([0: 2, 1: 0, 2: 3])), .turn(to: 2, entry: .first))
        XCTAssertEqual(nav.page, 2)
    }

    func testOnlyBlankPagesAheadMeansTheEnd() {
        var nav = SmartNavigator(pageCount: 3, page: 0, step: 1)
        XCTAssertEqual(nav.move(1, stepCount: counts([0: 2, 1: 0, 2: 0])), .edge(direction: 1))
        XCTAssertEqual(nav.page, 0)
    }

    func testPlaceRestoresASavedPosition() {
        var nav = SmartNavigator(pageCount: 10)
        nav.place(page: 6, step: 3)
        XCTAssertEqual(nav.page, 6); XCTAssertEqual(nav.step, 3)
        nav.place(page: 99, step: 1)
        XCTAssertEqual(nav.page, 9, "clamped to the chapter")
    }

    func testEmptyChapter() {
        var nav = SmartNavigator(pageCount: 0)
        XCTAssertEqual(nav.move(1, stepCount: counts([:])), .edge(direction: 1))
    }
}
