import KatusCore

extension OnDeviceModel {
    var displayName: String {
        switch self {
        case .apple: "Apple Intelligence"
        case .gemma: "Gemma 4 E2B"
        }
    }
}
