import CarrierSwitchCore
import SwiftUI
import UniformTypeIdentifiers

extension Binding where Value == Bool {
    @MainActor
    static func isPresent<T>(_ source: Binding<T?>) -> Binding<Bool> {
        Binding(
            get: { source.wrappedValue != nil },
            set: { isPresented in
                if !isPresented {
                    source.wrappedValue = nil
                }
            }
        )
    }
}

extension View {
    func transferFolderImporter(
        isPresented: Binding<Bool>,
        model: CarrierSwitchModel,
        onComplete: (@MainActor () async -> Void)? = nil
    ) -> some View {
        fileImporter(
            isPresented: isPresented,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else {
                    return
                }
                Task {
                    await model.setTransferFolder(url)
                    await onComplete?()
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    model.alert = ModelAlert(
                        title: String(localized: .alertFolderPickerFailed),
                        message: error.localizedDescription
                    )
                }
            }
        }
    }
}
