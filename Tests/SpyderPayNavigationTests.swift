import XCTest
@testable import Console

final class SpyderPayNavigationTests: XCTestCase {
    @MainActor func testFiveIndependentTabsAndCardSubpage() {
        XCTAssertEqual(SpyderPayTab.allCases.map(\.rawValue), ["home", "transfer", "payment", "history", "profile"])
        for tab in SpyderPayTab.allCases { XCTAssertEqual(SpyderPayTab(page: tab.page), tab) }
        XCTAssertEqual(SpyderPayTab(page: .card), .home)
    }
    func testTenUniqueAccentChoices() {
        XCTAssertEqual(SpyderPayAccent.allCases.count, 10)
        XCTAssertEqual(Set(SpyderPayAccent.allCases.map(\.id)).count, 10)
    }
}
