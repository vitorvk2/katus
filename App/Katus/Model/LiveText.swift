import Observation

/// Text that grows while an agent streams: a job's reply, or a run's transcript. Each one is
/// observed on its own, so a delta redraws only the view showing it.
@Observable
final class LiveText {
    private(set) var value = ""

    func append(_ text: String) {
        value += text
    }

    func clear() {
        if !value.isEmpty { value = "" }
    }
}
