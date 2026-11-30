//
//  DevianController.swift
//  boringNotch
//
//  Owns Devian's mood: which reaction is playing, whether it is napping, and
//  whether animation should pause because nobody can see it.
//

import AppKit
import Combine
import CoreGraphics
import SwiftUI

@MainActor
final class DevianController: ObservableObject {
    static let shared = DevianController()

    /// The scripted moment playing now, if any.
    @Published private(set) var reaction: DevianReaction?
    /// When `reaction` started; the sprite clock for one-shots.
    @Published private(set) var reactionStartedAt = Date()
    /// Bumps on every reaction so views can fire one-shot spring motion.
    @Published private(set) var reactionID = 0
    /// No keyboard or mouse input for `DevianBehavior.sleepyAfter`.
    @Published private(set) var isSleepy = false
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
    private var reactionTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private init() {
        observeSystem()
        observeApp()
    }

    // MARK: - Events from the notch

    /// A Devian view came on screen.
    func viewAppeared() {
        visibleViews += 1
        if visibleViews == 1 { startIdleMonitor() }
        if pendingCelebration {
            pendingCelebration = false
            play(.celebrate)
        }
        Self.scheduleSnapshotIfRequested()
    }

    func viewDisappeared() {
        visibleViews = max(0, visibleViews - 1)
        if visibleViews == 0 { stopIdleMonitor() }
    }

    func notchDidOpen() {
        if isSleepy { isSleepy = false }
        play(.walkOut)
    }

    func notchDidClose() {
        // Drop the open-notch greeting so the closed notch starts calm.
        if reaction == .walkOut || reaction == .wave { stopReaction() }
    }

    func hoverChanged(_ hovering: Bool) {
        guard hovering, isSleepy else { return }
        isSleepy = false
        play(.wake)
    }

    /// Plays now if Devian is on screen, otherwise as soon as it next appears
    /// (the charger notification hides the closed-notch Devian while it shows).
    func celebrate() {
        if visibleViews > 0 {
            play(.celebrate)
        } else {
            pendingCelebration = true
        }
    }

    func play(_ next: DevianReaction) {
        reactionTask?.cancel()
        reaction = next
        reactionStartedAt = Date()
        reactionID &+= 1
        let id = reactionID
        reactionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(next.duration))
            guard !Task.isCancelled, let self, self.reactionID == id else { return }
            if let following = next.next {
                self.play(following)
            } else {
                self.reaction = nil
            }
        }
    }

    private func stopReaction() {
        reactionTask?.cancel()
        reactionTask = nil
        reaction = nil
    }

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

    // MARK: - Idle (sleepy) detection

    /// Polls the HID idle time while Devian is visible: every 10 s while awake,
    /// every 2 s while napping so it wakes promptly when you come back.
    private func startIdleMonitor() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshSleepiness()
                try? await Task.sleep(for: .seconds(self.isSleepy ? 2 : 10))
            }
        }
    }

    private func stopIdleMonitor() {
        idleTask?.cancel()
        idleTask = nil
    }

    private func refreshSleepiness() {
        guard !isPaused else { return }
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        let sleepy = idle >= DevianBehavior.sleepyAfter
        guard sleepy != isSleepy else { return }
        isSleepy = sleepy
        if !sleepy { play(.wake) }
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
    /// seconds after Devian first shows. It renders the app's own view tree, so
    /// it works without Screen Recording permission; it does nothing otherwise.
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
    }
}
