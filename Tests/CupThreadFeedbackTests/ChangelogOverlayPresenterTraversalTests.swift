#if canImport(UIKit) && !os(watchOS)
import Testing
import UIKit
@testable import CupThreadFeedback

/// Regression coverage for issue #647: the presenter traversal must terminate
/// on empty containers. The old `topViewController(base:)` recursed with a
/// `nil` base when a navigation/tab controller had no visible or selected
/// child, which reset the walk to the window's root and recursed forever
/// (main-thread stack overflow).
///
/// These tests are UIKit-only, so they compile and run on iOS, visionOS, and
/// tvOS hosts; `swift test` on macOS skips the whole file.
@Suite("ChangelogOverlayPresenterTraversal")
@MainActor
struct ChangelogOverlayPresenterTraversalTests {
    @Test func emptyNavigationControllerReturnsItself() {
        let nav = UINavigationController()
        #expect(topViewController(from: nav) === nav)
    }

    @Test func navigationControllerDescendsToItsVisibleChild() {
        let nav = UINavigationController()
        let child = UIViewController()
        nav.setViewControllers([child], animated: false)
        #expect(topViewController(from: nav) === child)
    }

    @Test func emptyTabBarControllerReturnsItself() {
        let tab = UITabBarController()
        #expect(topViewController(from: tab) === tab)
    }

    @Test func tabBarControllerDescendsToItsSelectedChild() {
        let tab = UITabBarController()
        let first = UIViewController()
        let second = UIViewController()
        tab.viewControllers = [first, second]
        tab.selectedIndex = 1
        #expect(topViewController(from: tab) === second)
    }

    @Test func nestedTabBarNavigationTraversalTerminatesAtTheLeaf() {
        // Tab → navigation → navigation → leaf, the shape of a typical app
        // hierarchy; every level has a child, so the walk must descend.
        let tab = UITabBarController()
        let outerNav = UINavigationController()
        let innerNav = UINavigationController()
        let leaf = UIViewController()
        innerNav.setViewControllers([leaf], animated: false)
        outerNav.setViewControllers([innerNav], animated: false)
        tab.viewControllers = [outerNav]
        #expect(topViewController(from: tab) === leaf)
    }

    @Test func emptyContainersInsideAContainerTerminateImmediately() {
        // A navigation controller whose visible child is an empty tab bar
        // controller: the old code recursed with `nil` from the tab and
        // overflowed the stack.
        let outerNav = UINavigationController()
        let emptyTab = UITabBarController()
        outerNav.setViewControllers([emptyTab], animated: false)
        #expect(topViewController(from: outerNav) === emptyTab)

        // And the mirror shape: an empty navigation controller inside a tab.
        let outerTab = UITabBarController()
        let emptyNav = UINavigationController()
        outerTab.viewControllers = [emptyNav]
        #expect(topViewController(from: outerTab) === emptyNav)
    }
}
#endif
