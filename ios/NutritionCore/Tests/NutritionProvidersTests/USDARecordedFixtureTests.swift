import Foundation
import Testing
@testable import NutritionProviders

private struct RecordedUSDATransport: OpenFoodFactsTransport {
    let body: Data

    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    func get(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
        try await get(request)
    }
}

/// A recorded reply (see Fixtures/usda/README.md) reads with the basis its serving unit states.
@Test func recordedBrandedReplyKeepsVolumeAndWeightServingsApart() async throws {
    let url = try #require(
        Bundle.module.url(forResource: "branded_ml", withExtension: "json", subdirectory: "Fixtures/usda"))
    let client = USDAFoodDataClient(apiKey: "unused", transport: RecordedUSDATransport(body: try Data(contentsOf: url)))

    guard case .results(let foods) = await client.search(query: "olive oil") else {
        Issue.record("the recorded reply gave no results")
        return
    }

    let poured = try #require(foods.first { $0.fdcId == 1_908_628 })
    #expect(poured.isVolume)
    #expect(poured.servingMilliliters == 15)
    #expect(poured.servingGrams == nil)
    #expect(poured.nutrientsPer100g["energyKcal"] == .known(800, .kcal))

    let weighed = try #require(foods.first { $0.fdcId == 2_073_857 })
    #expect(!weighed.isVolume)
    #expect(weighed.servingGrams == 14)
}
