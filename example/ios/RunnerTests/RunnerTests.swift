import UserNotifications
import XCTest

@testable import synheart_behavior

private final class HostDelegate: NSObject, UNUserNotificationCenterDelegate {}

final class NotificationCollectorTests: XCTestCase {
  private let center = UNUserNotificationCenter.current()
  private let host = HostDelegate()
  private var original: UNUserNotificationCenterDelegate?
  private var actions: [String] = []

  override func setUp() {
    super.setUp()
    original = center.delegate
    center.delegate = host
    actions = []
  }

  override func tearDown() {
    center.delegate = original
    super.tearDown()
  }

  private func makeCollector(
    attention: Bool = true, install: Bool = false, ignoredMs: Double = 30_000
  ) -> NotificationCollector {
    let collector = NotificationCollector(
      config: config(attention: attention, install: install), ignoredThresholdMs: ignoredMs)
    collector.setEventHandler { [weak self] event in
      self?.actions.append(event.metrics["action"] as? String ?? "?")
    }
    collector.startMonitoring()
    return collector
  }

  private func config(attention: Bool = true, install: Bool) -> BehaviorConfig {
    BehaviorConfig(enableAttentionSignals: attention, installNotificationDelegate: install)
  }

  func testLeavesTheHostDelegateAloneByDefault() {
    let collector = makeCollector()
    XCTAssertTrue(center.delegate === host)
    collector.dispose()
    XCTAssertTrue(center.delegate === host)
  }

  func testInstallsOnOptInAndRestoresTheHostDelegate() {
    let collector = makeCollector(install: true)
    XCTAssertTrue(center.delegate === collector)
    collector.dispose()
    XCTAssertTrue(center.delegate === host)
  }

  func testNeedsAttentionSignalsToInstall() {
    let collector = makeCollector(attention: false, install: true)
    XCTAssertTrue(center.delegate === host)
    collector.dispose()
  }

  func testUpdateConfigInstallsAndRestores() {
    let collector = makeCollector()
    collector.updateConfig(config(install: true))
    XCTAssertTrue(center.delegate === collector)
    collector.updateConfig(config(attention: false, install: true))
    XCTAssertTrue(center.delegate === host)
    collector.dispose()
  }

  func testKeepsADelegateSetAfterIt() {
    let collector = makeCollector(install: true)
    let later = HostDelegate()
    center.delegate = later
    collector.dispose()
    XCTAssertTrue(center.delegate === later)
  }

  func testOpenedReplacesIgnored() {
    let collector = makeCollector(ignoredMs: 50)
    collector.noteDelivered(id: "a")
    collector.noteOpened(id: "a")
    waitPastIgnoredTimer()
    XCTAssertEqual(actions, ["received", "opened"])
    collector.dispose()
  }

  func testIgnoredOnceWithoutATap() {
    let collector = makeCollector(ignoredMs: 50)
    collector.noteDelivered(id: "a")
    collector.noteDelivered(id: "a")
    waitPastIgnoredTimer()
    collector.noteOpened(id: "a")
    XCTAssertEqual(actions, ["received", "ignored"])
    collector.dispose()
  }

  func testOpenWithoutArrivalIsDropped() {
    let collector = makeCollector()
    collector.noteOpened(id: "a")
    XCTAssertEqual(actions, [])
    collector.dispose()
  }

  func testDisposeCancelsTheIgnoredTimer() {
    let collector = makeCollector(ignoredMs: 50)
    collector.noteDelivered(id: "a")
    collector.dispose()
    waitPastIgnoredTimer()
    XCTAssertEqual(actions, ["received"])
  }

  private func waitPastIgnoredTimer() {
    let done = expectation(description: "past the ignored timer")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { done.fulfill() }
    wait(for: [done], timeout: 5)
  }
}
