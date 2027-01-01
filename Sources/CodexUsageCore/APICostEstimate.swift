import Foundation

/// Standard short-context USD prices, checked 2026-11-19.
/// Source: https://developers.openai.com/api/docs/pricing
/// Aggregated usage cannot identify cache writes, context premiums or processing tiers.
public struct APITokenPrice {
    public let input: Decimal
    public let cached: Decimal
    public let output: Decimal
    public init(input: String, cached: String, output: String) {
        self.input = Decimal(string: input, locale: Locale(identifier: "en_US_POSIX"))!
        self.cached = Decimal(string: cached, locale: Locale(identifier: "en_US_POSIX"))!
        self.output = Decimal(string: output, locale: Locale(identifier: "en_US_POSIX"))!
    }
    public func cost(_ tokens: APITokens) -> Decimal? {
        guard tokens.input >= 0, tokens.output >= 0, tokens.cached >= 0, tokens.cached <= tokens.input else { return nil }
        return (Decimal(tokens.input - tokens.cached) * input + Decimal(tokens.cached) * cached + Decimal(tokens.output) * output) / 1_000_000
    }
    public static let standard: [String: APITokenPrice] = [
        "gpt-6.2-astra": .init(input: "8", cached: "0.4", output: "40"),
        "gpt-6.2-sol": .init(input: "2", cached: "0.1", output: "10"),
        "gpt-6-astra": .init(input: "10", cached: "1", output: "50"),
        "gpt-6.1-sol": .init(input: "2", cached: "0.1", output: "10"),
        "gpt-6.1-terra": .init(input: "1", cached: "0.05", output: "5"),
        "gpt-6-luna": .init(input: "0.1", cached: "0.01", output: "0.5"),
        "gpt-6-sol": .init(input: "2", cached: "0.2", output: "10"),
        "gpt-5.6-sol": .init(input: "4", cached: "0.4", output: "20"),
        "gpt-5.6-terra": .init(input: "2", cached: "0.2", output: "12"),
        "gpt-5.6-luna": .init(input: "0.2", cached: "0.02", output: "1.2"),
        "gpt-5.4-mini": .init(input: "0.75", cached: "0.075", output: "4.5"),
        "gpt-5.4-nano": .init(input: "0.2", cached: "0.02", output: "1.25"),
        "gpt-5.2": .init(input: "1.75", cached: "0.175", output: "14"),
        "gpt-5.1": .init(input: "1.25", cached: "0.125", output: "10"),
        "gpt-5": .init(input: "1.25", cached: "0.125", output: "10"),
        "gpt-5-mini": .init(input: "0.25", cached: "0.025", output: "2"),
        "gpt-5-nano": .init(input: "0.05", cached: "0.005", output: "0.4"),
        "gpt-4.1": .init(input: "2", cached: "0.5", output: "8"),
        "gpt-4.1-mini": .init(input: "0.4", cached: "0.1", output: "1.6"),
        "gpt-4o": .init(input: "2.5", cached: "1.25", output: "10"),
        "gpt-4o-mini": .init(input: "0.15", cached: "0.075", output: "0.6"),
        "o3": .init(input: "2", cached: "0.5", output: "8")
    ]
    /// Image 2.5 rates: https://developers.openai.com/api/docs/guides/image-generation
    /// Never apply a text price to an undifferentiated image token total.
    public static func cost(_ tokens: APITokens, model: String) -> Decimal? {
        let base = model.replacingOccurrences(of: #"-\d{4}-\d{2}-\d{2}$"#, with: "", options: .regularExpression)
        guard ["gpt-image-2.5-flare", "gpt-image-2.5-sunburst"].contains(base) else { return lookup(model)?.cost(tokens) }
        guard let text = tokens.textInput, let image = tokens.imageInput,
              let cachedText = tokens.cachedTextInput, let cachedImage = tokens.cachedImageInput,
              let outputText = tokens.textOutput, let outputImage = tokens.imageOutput,
              text >= 0, image >= 0, cachedText >= 0, cachedImage >= 0, outputImage >= 0,
              cachedText <= text, cachedImage <= image,
              text + image == tokens.input, cachedText + cachedImage == tokens.cached,
              outputText == 0, outputImage == tokens.output else { return nil }
        let textCost = Decimal(text - cachedText) * 5 + Decimal(cachedText) * Decimal(string: "1.25")!
        let imageCost = Decimal(image - cachedImage) * 8 + Decimal(cachedImage) * 2 + Decimal(outputImage) * 30
        return (textCost + imageCost) / 1_000_000
    }
    public static func lookup(_ model: String) -> APITokenPrice? {
        if let price = standard[model] { return price }
        // Only official YYYY-MM-DD snapshot suffixes inherit a base model's price.
        guard model.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return standard[String(model.dropLast(11))]
    }
}

public struct APICostEstimate {
    public let data: APIUsageData
    public let unpricedModels: [String]
    public var isPartial: Bool { !unpricedModels.isEmpty }
    public var totalUSD: Decimal? { data.costs["USD"] }
    public init(usage: APIUsageData) {
        var data = APIUsageData(), unknown: [String] = []
        var daily: [Date: Decimal] = [:]
        for model in usage.models {
            guard let cost = APITokenPrice.cost(model.tokens, model: model.id),
                  (usage.modelDays[model.id] ?? []).allSatisfy({ APITokenPrice.cost($0.tokens, model: model.id) != nil }) else {
                unknown.append(model.id); continue
            }
            data.costs["USD", default: 0] += cost
            data.costItems.append(APICostItem(name: model.id, currency: "USD", value: cost))
            for day in usage.modelDays[model.id] ?? [] { daily[day.date, default: 0] += APITokenPrice.cost(day.tokens, model: model.id)! }
        }
        // A successful empty usage response is genuinely zero; unknown models are unavailable.
        if usage.models.isEmpty { data.costs["USD"] = 0 }
        if data.costs["USD"] != nil {
            data.days = usage.days.map { APIDay(date: $0.date, tokens: $0.tokens, costs: ["USD": daily[$0.date] ?? 0]) }
        }
        self.data = data; unpricedModels = unknown.sorted()
    }
}
