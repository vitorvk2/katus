import KatusCore

/// Lets `Table` and `ForEach` identify routing decisions by their stored id.
extension Decision: @retroactive Identifiable {}
