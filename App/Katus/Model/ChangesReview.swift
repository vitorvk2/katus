/// A job whose changes are open for review in the main window.
struct ChangesReview: Identifiable, Hashable {
    let jobID: String
    var id: String { jobID }
}
