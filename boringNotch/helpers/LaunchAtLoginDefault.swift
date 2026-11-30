//
//  LaunchAtLoginDefault.swift
//  boringNotch
//
//  Turns "Launch at login" on once, the first time an installed copy of the
//  app runs. After that the Settings toggle (LaunchAtLogin, which wraps the
//  same SMAppService.mainApp) is the only thing that changes it, so a user who
//  switches it off stays off.
//

import Foundation
import ServiceManagement

/// The part of `SMAppService` this needs, so tests can stand in for it.
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
}

extension SMAppService: LoginItemService {}

extension ProcessInfo {
    /// True inside an XCTest run (including the app launched as a test host).
    var isRunningUnitTests: Bool {
        environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
    }
}

struct LaunchAtLoginDefault {
    enum Decision: Equatable {
        /// Register the app as a login item, then remember that we did.
        case register
        /// Already on (or waiting for the user's approval): just remember.
        case markApplied
        /// Not installed yet (an Xcode build, a mounted DMG): try on a later launch.
        case notInstalled
        /// Applied before, or running under tests: leave it alone.
        case skip
    }

    var service: LoginItemService
    var bundleURL: URL
    var isRunningTests: Bool
    var hasApplied: () -> Bool
    var setApplied: () -> Void

    /// Bookkeeping only, not a user setting, so it isn't one of the Defaults keys.
    static let appliedDefaultsKey = "launchAtLoginDefaultApplied"

    static var live: LaunchAtLoginDefault {
        let defaults = UserDefaults.standard
        return LaunchAtLoginDefault(
            service: SMAppService.mainApp,
            bundleURL: Bundle.main.bundleURL,
            isRunningTests: ProcessInfo.processInfo.isRunningUnitTests,
            hasApplied: { defaults.bool(forKey: appliedDefaultsKey) },
            setApplied: { defaults.set(true, forKey: appliedDefaultsKey) }
        )
    }

    static func decide(
        hasApplied: Bool,
        isRunningTests: Bool,
        bundleURL: URL,
        status: SMAppService.Status
    ) -> Decision {
        if hasApplied || isRunningTests { return .skip }
        guard isInstalled(bundleURL) else { return .notInstalled }
        switch status {
        case .enabled, .requiresApproval:
            return .markApplied
        default:
            return .register
        }
    }

    /// Only copies in /Applications or ~/Applications register themselves, so
    /// Xcode builds in DerivedData never end up in Login Items.
    static func isInstalled(_ bundleURL: URL) -> Bool {
        let parts = bundleURL.standardizedFileURL.pathComponents
        guard parts.last?.hasSuffix(".app") == true else { return false }
        if parts.count >= 3, parts[1] == "Applications" { return true }
        return parts.count >= 5 && parts[1] == "Users" && parts[3] == "Applications"
    }

    @discardableResult
    func applyIfNeeded() -> Decision {
        let decision = Self.decide(
            hasApplied: hasApplied(),
            isRunningTests: isRunningTests,
            bundleURL: bundleURL,
            status: service.status
        )
        switch decision {
        case .register:
            do {
                try service.register()
            } catch {
                // Don't retry every launch: the Settings toggle shows the real state.
                NSLog("Launch at login could not be turned on: \(error.localizedDescription)")
            }
            setApplied()
        case .markApplied:
            setApplied()
        case .notInstalled, .skip:
            break
        }
        return decision
    }
}
