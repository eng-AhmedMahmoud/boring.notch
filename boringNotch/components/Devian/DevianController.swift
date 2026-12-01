//
//  DevianController.swift
//  boringNotch
//
//  App-wide state Devian reacts to: celebrations (charger plugged in, files
//  dropped on the shelf), whether you've stepped away, whether anyone can see
//  him at all, and which once-a-day moments have happened.
//

import AppKit
import Combine
import CoreGraphics
import SwiftUI

@MainActor
final class DevianController: ObservableObject {
    static let shared = DevianController()

    /// Bumps when Devian should celebrate.
    @Published private(set) var celebrationID = 0
    /// No keyboard or mouse input for `DevianDirector.awayAfter`.
    @Published private(set) var isUserAway = false
    /// Displays asleep, Mac asleep, screen locked or the session switched away.
    @Published private(set) var isPaused = false

    private enum PauseReason: Hashable {
        case screensAsleep, systemAsleep, screenLocked, sessionInactive
    }

    private var pauseReasons: Set<PauseReason> = [] {
        didSet { isPaused = !pauseReasons.isEmpty }
    }
    private var visibleViews = 0
    private var pendingCelebration = false
    private var momentsDone: Set<String> = []
    private var idleTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private init() {
        observeSystem()
        observeApp()
    }

    // MARK: - Visibility

    /// A Devian stage came on screen.
    func viewAppeared() {
        visibleViews += 1
        if visibleViews == 1 { startIdleMonitor() }
        if pendingCelebration {
            pendingCelebration = false
            // Next run loop, so the new stage has seen the current id first.
            DispatchQueue.main.async { self.celebrationID &+= 1 }
        }
        Self.scheduleSnapshotIfRequested()
    }

    func viewDisappeared() {
        visibleViews = max(0, visibleViews - 1)
        if visibleViews == 0 { stopIdleMonitor() }
    }

    /// Plays now if Devian is on screen, otherwise as soon as he next appears
    /// (the charger notification hides the closed-notch Devian while it shows).
    func celebrate() {
        if visibleViews > 0 {
            celebrationID &+= 1
        } else {
            pendingCelebration = true
        }
    }

    // MARK: - Once-a-day moments

    func isMomentDue(_ key: String) -> Bool { !momentsDone.contains(key) }

    func markMoment(_ key: String) { momentsDone.insert(key) }

    // MARK: - App state

    private func observeApp() {
        BatteryStatusViewModel.shared.$isPluggedIn
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pluggedIn in
                if pluggedIn { self?.celebrate() }
            }
            .store(in: &cancellables)

        ShelfStateViewModel.shared.$items
            .map(\.count)
            .removeDuplicates()
            .scan((previous: 0, current: 0)) { pair, count in (pair.current, count) }
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pair in
                if pair.current > pair.previous { self?.celebrate() }
            }
            .store(in: &cancellables)
    }

    // MARK: - Away detection

    /// Polls the HID idle time while Devian is visible: every 10 s while you're
    /// here, every 2 s while you're away so he wakes promptly when you're back.
    private func startIdleMonitor() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshAway()
                try? await Task.sleep(for: .seconds(self.isUserAway ? 2 : 10))
            }
        }
    }

    private func stopIdleMonitor() {
        idleTask?.cancel()
        idleTask = nil
    }

    private func refreshAway() {
        guard !isPaused else { return }
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        let away = idle >= DevianDirector.awayAfter
        if away != isUserAway { isUserAway = away }
    }

    // MARK: - Pausing when nobody can see Devian

    private func observeSystem() {
        let workspace = NSWorkspace.shared.notificationCenter
        let pairs: [(Notification.Name, Notification.Name, PauseReason)] = [
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .screensAsleep),
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, .systemAsleep),
            (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, .sessionInactive),
        ]
        for (pause, resume, reason) in pairs {
            workspace.publisher(for: pause)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.pauseReasons.insert(reason) }
                .store(in: &cancellables)
            workspace.publisher(for: resume)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.pauseReasons.remove(reason) }
                .store(in: &cancellables)
        }

        let distributed = DistributedNotificationCenter.default()
        distributed.publisher(for: Notification.Name("com.apple.screenIsLocked"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.pauseReasons.insert(.screenLocked) }
            .store(in: &cancellables)
        distributed.publisher(for: Notification.Name("com.apple.screenIsUnlocked"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.pauseReasons.remove(.screenLocked) }
            .store(in: &cancellables)
    }

    // MARK: - Verification snapshot

    private static var snapshotScheduled = false

    /// `--devian-snapshot <path.png>` writes a picture of the notch window a few
    /// seconds after Devian first shows; `--devian-frames <dir>` adds 24 renders
    /// of Devian mid-animation, half a second apart from his first moments. Both render the app's own
    /// layers, so they work without Screen Recording permission. Inert otherwise.
    private static func scheduleSnapshotIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard !snapshotScheduled,
              let flag = args.firstIndex(of: "--devian-snapshot"),
              args.indices.contains(flag + 1)
        else { return }
        snapshotScheduled = true
        let url = URL(fileURLWithPath: args[flag + 1])
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard let window = NSApp.windows.first(where: { $0 is BoringNotchSkyLightWindow && $0.isVisible }),
                  let view = window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: url)
            }
        }
        guard let dirFlag = args.firstIndex(of: "--devian-frames"), args.indices.contains(dirFlag + 1) else { return }
        let dir = URL(fileURLWithPath: args[dirFlag + 1], isDirectory: true)
        Task { @MainActor in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? await Task.sleep(for: .milliseconds(500))
            for i in 0..<24 {
                for (n, stage) in DevianStageView.onScreen.allObjects.enumerated() {
                    if let frame = stage.captureLiveFrame()?.representation(using: .png, properties: [:]) {
                        try? frame.write(to: dir.appendingPathComponent(String(format: "devian-%d-%02d.png", n, i)))
                    }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}
