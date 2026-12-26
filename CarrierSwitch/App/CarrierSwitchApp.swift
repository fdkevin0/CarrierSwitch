import CarrierSwitchCore
import SwiftUI

@main
struct CarrierSwitchApp: App {
    @State private var model: CarrierSwitchModel

    init() {
        #if DEBUG
            if let testModel = UITestHarness.makeModelIfConfigured() {
                _model = State(initialValue: testModel)
                return
            }
        #endif
        _model = State(initialValue: CarrierSwitchModel())
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
        }
    }
}
