import SwiftUI

@main
struct CoreVitalsApp: App {
    @State private var coordinator: VitalsCoordinator

    init() {
        let coordinator = VitalsCoordinator()
        // Synchronously, during app init — NOT from a view's `.task`.
        //
        // When iOS relaunches this app in the background because a paired sensor produced
        // a BLE event, it creates no window and instantiates no view. Anything deferred to
        // `.task` or `onAppear` therefore never runs. If the CBCentralManager were built
        // there, it would never be rebuilt on relaunch, `willRestoreState` would never be
        // delivered, and the event that woke the app would be dropped — which is precisely
        // the overnight-eviction case that state restoration exists to survive.
        coordinator.startBluetooth()
        _coordinator = State(initialValue: coordinator)
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                DashboardView(coordinator: coordinator)
            }
        }
    }
}
