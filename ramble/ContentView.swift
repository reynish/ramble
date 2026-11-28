import SwiftUI

public struct ContentView: View {
    @Bindable public var coordinator: DictationCoordinator

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        MainDashboardView(coordinator: coordinator)
    }
}
