/// The three parts of the Memory screen.
enum MemorySection: Hashable, CaseIterable {
    case search
    case review
    case knowledge

    var title: String {
        switch self {
        case .search: "Search"
        case .review: "To review"
        case .knowledge: "Knowledge"
        }
    }
}
