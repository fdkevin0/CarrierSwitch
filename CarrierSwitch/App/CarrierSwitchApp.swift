import SwiftUI

@main
struct CarrierSwitchApp: App {
    @State private var model: CarrierSwitchModel
    private let isUnitTestHost: Bool

    init() {
        #if DEBUG
            if UITestHarness.isRunningUnitTests {
                _model = State(initialValue: CarrierSwitchModel(defaults: nil))
                isUnitTestHost = true
                return
            }
            if let testModel = UITestHarness.makeModelIfConfigured() {
                _model = State(initialValue: testModel)
                isUnitTestHost = false
                return
            }
        #endif
        _model = State(initialValue: CarrierSwitchModel())
        isUnitTestHost = false
    }

    var body: some Scene {
        WindowGroup {
            if isUnitTestHost {
                Color.clear
            } else {
                ContentView()
                    .environment(model)
            }
        }
    }
}
