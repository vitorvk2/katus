import KatusCore
import SwiftUI

/// What agents learned about tools and projects. It lives in Katus, not in your vault.
struct KnowledgeList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.knowledge) { entry in
            KnowledgeRow(entry: entry)
        }
        .overlay {
            if model.knowledge.isEmpty {
                ContentUnavailableView("No knowledge yet", systemImage: "lightbulb",
                                       description: Text("When an agent learns how something works, for example how to run a repository's tests, it is kept here for later jobs."))
            }
        }
    }
}
