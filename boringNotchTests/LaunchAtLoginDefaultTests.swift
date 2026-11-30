//
//  LaunchAtLoginDefaultTests.swift
//  boringNotchTests
//

import ServiceManagement
import XCTest

private final class FakeLoginItemService: LoginItemService {
    var status: SMAppService.Status
    var registerCalls = 0
    var registerError: Error?

    init(status: SMAppService.Status) {
        self.status = status
    }

    func register() throws {
        registerCalls += 1
        if let registerError { throw registerError }
        status = .enabled
    }
}

final class LaunchAtLoginDefaultTests: XCTestCase {
    private let installed = URL(fileURLWithPath: "/Applications/boringNotch.app")
    private var applied = false

    private func subject(
        _ service: FakeLoginItemService,
        bundleURL: URL? = nil,
        isRunningTests: Bool = false
    ) -> LaunchAtLoginDefault {
        LaunchAtLoginDefault(
            service: service,
            bundleURL: bundleURL ?? installed,
            isRunningTests: isRunningTests,
            hasApplied: { [unowned self] in self.applied },
            setApplied: { [unowned self] in self.applied = true }
        )
    }

    override func setUp() {
        super.setUp()
        applied = false
    }

    func testFirstInstalledRunTurnsLaunchAtLoginOn() {
        let service = FakeLoginItemService(status: .notRegistered)

        XCTAssertEqual(subject(service).applyIfNeeded(), .register)
        XCTAssertEqual(service.registerCalls, 1)
        XCTAssertEqual(service.status, .enabled)
        XCTAssertTrue(applied)
    }

    func testDefaultIsAppliedOnlyOnce() {
        let service = FakeLoginItemService(status: .notRegistered)
        subject(service).applyIfNeeded()

        // The user switches it off in Settings; later launches respect that.
        service.status = .notRegistered
        XCTAssertEqual(subject(service).applyIfNeeded(), .skip)
        XCTAssertEqual(service.registerCalls, 1)
    }

    func testAlreadyEnabledIsLeftAlone() {
        let service = FakeLoginItemService(status: .enabled)

        XCTAssertEqual(subject(service).applyIfNeeded(), .markApplied)
        XCTAssertEqual(service.registerCalls, 0)
        XCTAssertTrue(applied)
    }

    func testAwaitingApprovalIsLeftAlone() {
        let service = FakeLoginItemService(status: .requiresApproval)

        XCTAssertEqual(subject(service).applyIfNeeded(), .markApplied)
        XCTAssertEqual(service.registerCalls, 0)
    }

    func testXcodeBuildsNeverRegister() {
        let service = FakeLoginItemService(status: .notRegistered)
        let derivedData = URL(fileURLWithPath: "/Users/dev/Library/Developer/Xcode/DerivedData/boringNotch/Build/Products/Release/boringNotch.app")

        XCTAssertEqual(subject(service, bundleURL: derivedData).applyIfNeeded(), .notInstalled)
        XCTAssertEqual(service.registerCalls, 0)
        XCTAssertFalse(applied, "should still apply once the app is installed")
    }

    func testTestRunsNeverRegister() {
        let service = FakeLoginItemService(status: .notRegistered)

        XCTAssertEqual(subject(service, isRunningTests: true).applyIfNeeded(), .skip)
        XCTAssertEqual(service.registerCalls, 0)
        XCTAssertFalse(applied)
    }

    func testFailedRegistrationIsNotRetriedEveryLaunch() {
        let service = FakeLoginItemService(status: .notRegistered)
        service.registerError = NSError(domain: "SMAppServiceErrorDomain", code: 1)

        XCTAssertEqual(subject(service).applyIfNeeded(), .register)
        XCTAssertTrue(applied)
        XCTAssertEqual(subject(service).applyIfNeeded(), .skip)
        XCTAssertEqual(service.registerCalls, 1)
    }

    func testInstalledLocations() {
        XCTAssertTrue(LaunchAtLoginDefault.isInstalled(URL(fileURLWithPath: "/Applications/boringNotch.app")))
        XCTAssertTrue(LaunchAtLoginDefault.isInstalled(URL(fileURLWithPath: "/Applications/Utilities/boringNotch.app")))
        XCTAssertTrue(LaunchAtLoginDefault.isInstalled(URL(fileURLWithPath: "/Users/dev/Applications/boringNotch.app")))
        XCTAssertFalse(LaunchAtLoginDefault.isInstalled(URL(fileURLWithPath: "/Volumes/Boring Notch/boringNotch.app")))
        XCTAssertFalse(LaunchAtLoginDefault.isInstalled(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/boringNotch.app")))
        XCTAssertFalse(LaunchAtLoginDefault.isInstalled(URL(fileURLWithPath: "/Applications")))
    }

    func testLiveFlagUsesItsOwnKey() {
        XCTAssertEqual(LaunchAtLoginDefault.appliedDefaultsKey, "launchAtLoginDefaultApplied")
    }

    func testTestRunIsDetected() {
        XCTAssertTrue(ProcessInfo.processInfo.isRunningUnitTests)
    }
}
