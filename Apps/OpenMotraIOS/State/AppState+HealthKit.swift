import Foundation
import SwiftUI
import OpenMotraDomain

extension OpenMotraAppState {
    public func preferenceBinding<T>(_ keyPath: WritableKeyPath<WorkoutPreferences, T>) -> Binding<T> {
        Binding(
            get: { self.preferences[keyPath: keyPath] },
            set: { val in
                self.preferences[keyPath: keyPath] = val
                UIApplication.shared.isIdleTimerDisabled = self.activeWorkout != nil && self.preferences.keepScreenAwake
                self.syncAuxiliaryMotionSensors()
                Task { await self.persist() }
            }
        )
    }

    public func startHealthKitObserver() {
        healthKit.startObserving { [weak self] in
            guard let self else { return }
            Task { await self.syncAppleHealth(force: false, ignoreThrottle: true) }
        }
    }

    @discardableResult
    public func connectAppleHealth() async -> Bool {
        let ok = await healthKit.requestAuthorization()
        preferences.hasCompletedHealthSetup = true
        await persist()
        if ok {
            startHealthKitObserver()
        }
        await syncAppleHealth(force: true)
        return ok
    }

    public func dismissHealthSetup() async {
        guard !preferences.hasCompletedHealthSetup else { return }
        preferences.hasCompletedHealthSetup = true
        await persist()
    }

    @discardableResult
    public func syncAppleHealth(force: Bool = false, ignoreThrottle: Bool = false) async -> Int {
        guard hasLoadedFromDisk, healthKit.isSupported else { return 0 }

        if let existingTask = activeHealthSyncTask {
            if force { pendingHealthSyncForce = true }
            if ignoreThrottle { pendingHealthSyncIgnoreThrottle = true }
            return await existingTask.value
        }

        let task = Task<Int, Never> { @MainActor in
            var nextForce = force
            var nextIgnoreThrottle = ignoreThrottle
            var totalImported = 0
            while true {
                self.pendingHealthSyncForce = false
                self.pendingHealthSyncIgnoreThrottle = false
                totalImported += await self.performAppleHealthSync(force: nextForce, ignoreThrottle: nextIgnoreThrottle)
                if self.pendingHealthSyncForce || self.pendingHealthSyncIgnoreThrottle {
                    nextForce = self.pendingHealthSyncForce
                    nextIgnoreThrottle = self.pendingHealthSyncIgnoreThrottle
                    continue
                }
                break
            }
            self.activeHealthSyncTask = nil
            return totalImported
        }
        activeHealthSyncTask = task
        return await task.value
    }

    private func performAppleHealthSync(force: Bool, ignoreThrottle: Bool) async -> Int {
        await healthKit.refreshAuthorizationStatus()
        guard healthKit.isAuthorized else { return 0 }

        startHealthKitObserver()

        let now = Date()
        if !force && !ignoreThrottle && now.timeIntervalSince(lastHealthSyncAt) < 60.0 {
            return 0
        }
        lastHealthSyncAt = now

        healthKit.setSyncing(true)
        defer { healthKit.setSyncing(false) }

        var didChange = false
        var importedCount = 0

        if preferences.syncBodyMetricsWithHealth {
            let bio = await healthKit.fetchBiometrics()
            if HealthSyncMapper.applyBiometrics(bio, to: &userProfile, now: now) {
                didChange = true
            }
        }

        if preferences.syncHealthWorkouts {
            let dismissedSet = Set(preferences.dismissedHealthKitUUIDs)
            let excludedHK = Set(sessions.compactMap(\.healthKitUUID)).union(dismissedSet)
            let excludedIDs = Set(sessions.map(\.id))
            let externalDTOs = await healthKit.fetchRecentExternalWorkouts(
                days: 90,
                limit: 100,
                excludingUUIDs: excludedHK,
                excludingIDs: excludedIDs
            )
            let mapped = externalDTOs.map {
                HealthSyncMapper.toWorkoutSession($0, maxHeartRateBPM: userProfile.maxHeartRateBPM)
            }
            let unique = HealthSyncMapper.deduplicateExternalWorkouts(
                mapped,
                against: sessions,
                dismissedHKUUIDs: dismissedSet
            )
            if !unique.isEmpty {
                sessions.insert(contentsOf: unique, at: 0)
                sessions.sort { $0.startedAt > $1.startedAt }
                importedCount = unique.count
                didChange = true
            }
        }

        if didChange {
            await persist()
        }
        lastHealthSyncFeedback = importedCount > 0
            ? (importedCount == 1 ? "Imported 1 workout" : "Imported \(importedCount) workouts")
            : "Up to date"
        return importedCount
    }

    func recordDismissedHealthKitUUID(_ uuid: UUID?) {
        guard let uuid else { return }
        if !preferences.dismissedHealthKitUUIDs.contains(uuid) {
            preferences.dismissedHealthKitUUIDs.append(uuid)
        }
        if preferences.dismissedHealthKitUUIDs.count > 500 {
            preferences.dismissedHealthKitUUIDs.removeFirst(preferences.dismissedHealthKitUUIDs.count - 500)
        }
    }
}
