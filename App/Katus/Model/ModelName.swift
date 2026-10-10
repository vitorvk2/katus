/// Model ids as people say them: "Gemma 4 E2B" instead of "mlx-community--gemma-4-e2b-it-4bit".
enum ModelName {
    static func display(_ id: String) -> String {
        let lower = id.lowercased()
        if lower.contains("gemma-4-e2b") { return "Gemma 4 E2B" }
        if lower.contains("gemma-4-e4b") { return "Gemma 4 E4B" }
        if ["haiku", "sonnet", "opus"].contains(lower) { return lower.capitalized }
        if lower == "openrouter/free" { return "free models" }
        return id.split(separator: "/").last.map(String.init) ?? id
    }
}
