import Foundation
import Testing
import NutritionDomain
@testable import NutritionProviders

private final class StubUSDATransport: OpenFoodFactsTransport, @unchecked Sendable {
    var status = 200
    var body = Data()
    var headers: [String: String] = [:]
    var error: Error?
    private(set) var requests: [URLRequest] = []

    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await get(request, maxBytes: USDAFoodDataClient.maxResponseBytes)
    }

    func get(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let error { throw error }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        return (body, response)
    }
}

private let sampleReply = """
{
  "foods": [
    {
      "fdcId": 1105314,
      "description": "Banana, raw",
      "dataType": "Foundation",
      "foodNutrients": [
        {"nutrientId": 1008, "nutrientNumber": "208", "value": 89},
        {"nutrientId": 1003, "nutrientNumber": "203", "value": 1.09},
        {"nutrientId": 1093, "nutrientNumber": "307", "value": 1},
        {"nutrientId": 9999, "nutrientNumber": "1", "value": 5}
      ]
    },
    {
      "fdcId": 2,
      "description": "  Protein bar  ",
      "dataType": "Branded",
      "brandOwner": "Acme Foods",
      "brandName": "Acme",
      "servingSize": 40,
      "servingSizeUnit": "g",
      "householdServingFullText": "1 bar",
      "foodNutrients": [{"nutrientId": 1008, "nutrientNumber": "208", "value": 200}]
    },
    {"fdcId": 3, "dataType": "Branded"},
    {"description": "No id", "dataType": "Branded"}
  ]
}
"""

@Test func searchSendsKeyInHeaderNotURL() async throws {
    let transport = StubUSDATransport()
    transport.body = Data(sampleReply.utf8)
    let client = USDAFoodDataClient(apiKey: "test-key-123", transport: transport)

    _ = await client.search(query: "banana")

    let request = try #require(transport.requests.first)
    #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "test-key-123")
    #expect(request.url?.absoluteString.contains("test-key-123") == false)
    #expect(request.url?.host == "api.nal.usda.gov")
    #expect(request.url?.absoluteString.contains("query=banana") == true)
}

@Test func parsesNutrientsServingsAndDropsNamelessRecords() async throws {
    let transport = StubUSDATransport()
    transport.body = Data(sampleReply.utf8)
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    let outcome = await client.search(query: "banana")

    guard case .results(let foods) = outcome else {
        Issue.record("expected results, got \(outcome)")
        return
    }
    #expect(foods.count == 2, "records without an fdcId are dropped, not fatal")
    #expect(foods[0].description == "Banana, raw")
    #expect(foods[0].nutrientsPer100g["energyKcal"] == .known(89, .kcal))
    #expect(foods[0].nutrientsPer100g["protein"] == .known(Decimal(string: "1.09")!, .g))
    #expect(foods[0].nutrientsPer100g["sodium"] == .known(1, .mg))
    #expect(foods[0].nutrientsPer100g["fat"] == nil, "a nutrient FDC does not give stays absent, never zero")
    #expect(foods[0].nutrientsPer100g.count == 3, "unmapped IDs are ignored; legacy nutrientNumber is never read")
    #expect(foods[0].servingGrams == nil)
    #expect(foods[1].description == "Protein bar")
    #expect(foods[1].brand == "Acme")
    #expect(foods[1].servingGrams == 40)
    #expect(foods[1].servingText == "1 bar")
}

@Test func tooShortQuerySendsNothing() async {
    let transport = StubUSDATransport()
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    #expect(await client.search(query: " a ") == .empty)
    #expect(transport.requests.isEmpty)
}

@Test func rateLimitHonoursRetryAfter() async {
    let transport = StubUSDATransport()
    transport.status = 429
    transport.headers = ["Retry-After": "30"]
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    #expect(await client.search(query: "rice") == .rateLimited(retryAfter: 30))
}

@Test func refusedKeyIsReportedWithoutEchoingIt() async {
    let transport = StubUSDATransport()
    transport.status = 403
    let client = USDAFoodDataClient(apiKey: "secret-key", transport: transport)

    let outcome = await client.search(query: "rice")

    #expect(outcome == .transport("the USDA key was refused"))
    if case .transport(let text) = outcome {
        #expect(!text.contains("secret-key"))
    }
}

@Test func emptyReplyIsEmpty() async {
    let transport = StubUSDATransport()
    transport.body = Data(#"{"foods": []}"#.utf8)
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    #expect(await client.search(query: "zzzzqq") == .empty)
}

@Test func malformedReplyIsATransportFailure() async {
    let transport = StubUSDATransport()
    transport.body = Data("not json".utf8)
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    #expect(await client.search(query: "rice") == .transport("the USDA reply could not be read"))
}

@Test func overlongQueryIsReportedAndNotSent() async {
    let transport = StubUSDATransport()
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    #expect(await client.search(query: String(repeating: "a", count: 81)) == .queryTooLong)
    #expect(transport.requests.isEmpty)
}

@Test func negativeRetryAfterIsIgnored() async {
    let transport = StubUSDATransport()
    transport.status = 429
    transport.headers = ["Retry-After": "-5"]
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    #expect(await client.search(query: "rice") == .rateLimited(retryAfter: nil))
}

@Test func emptyBrandNameFallsBackToBrandOwner() async throws {
    let transport = StubUSDATransport()
    transport.body = Data(#"{"foods":[{"fdcId":9,"description":"Oats","brandName":"","brandOwner":"Acme"}]}"#.utf8)
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    guard case .results(let foods) = await client.search(query: "oats") else {
        Issue.record("expected results")
        return
    }
    #expect(foods.first?.brand == "Acme")
}

@Test func legacyNutrientNumberAloneMapsNothing() async throws {
    let transport = StubUSDATransport()
    transport.body = Data(#"{"foods":[{"fdcId":5,"description":"Rice","foodNutrients":[{"nutrientNumber":"208","value":130}]}]}"#.utf8)
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    guard case .results(let foods) = await client.search(query: "rice") else {
        Issue.record("expected results")
        return
    }
    #expect(foods.first?.nutrientsPer100g.isEmpty == true)
}

@Test func oversizedSuccessfulReplyIsRefusedBeforeParsing() async {
    let transport = StubUSDATransport()
    transport.body = Data(count: USDAFoodDataClient.maxResponseBytes + 1)
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    #expect(await client.search(query: "rice") == .transport("response exceeded the local size limit"))
}

@Test func plusSignInQueryIsEncodedAsLiteral() async throws {
    let transport = StubUSDATransport()
    let client = USDAFoodDataClient(apiKey: "k", transport: transport)

    _ = await client.search(query: "mac + cheese")

    let url = try #require(transport.requests.first?.url?.absoluteString)
    #expect(url.contains("query=mac%20%2B%20cheese"))
    #expect(url.contains("dataType=Foundation,SR%20Legacy,Branded"))
}

@Test func retryAfterReadsSecondsAndHttpDates() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(USDAFoodDataClient.retryAfter("30", now: now) == 30)
    #expect(USDAFoodDataClient.retryAfter("inf", now: now) == nil)
    #expect(USDAFoodDataClient.retryAfter("-5", now: now) == nil)
    #expect(USDAFoodDataClient.retryAfter("garbage", now: now) == nil)
    let later = now.addingTimeInterval(120)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    #expect(USDAFoodDataClient.retryAfter(formatter.string(from: later), now: now) == 120)
    #expect(USDAFoodDataClient.retryAfter(formatter.string(from: now.addingTimeInterval(-60)), now: now) == 0)
}

@Test func listedPortionsKeepCupTablespoonAndTeaspoonWeights() throws {
    let body = Data(#"""
    {"foodPortions":[
      {"amount":1,"gramWeight":174,"modifier":"cup"},
      {"amount":1,"gramWeight":12.5,"measureUnit":{"name":"tbsp"}},
      {"amount":2,"gramWeight":10,"modifier":"teaspoon, heaping"},
      {"amount":1,"gramWeight":50,"modifier":"slice"},
      {"amount":1,"gramWeight":0,"modifier":"cup"}
    ]}
    """#.utf8)
    let grams = try USDAFoodDataClient.parsePortions(body)
    #expect(grams[.cup] == 174)
    #expect(grams[.tablespoon] == Decimal(string: "12.5"))
    #expect(grams[.teaspoon] == 5)
    #expect(grams.count == 3, "other measures and zero weights are not kept")
}

private func drinkReply(unit: String, size: String = "\"servingSize\": 240,") -> Data {
    Data("""
    {"foods": [{"fdcId": 7, "description": "Synthetic drink", "dataType": "Branded", \(size)
      "servingSizeUnit": "\(unit)",
      "foodNutrients": [{"nutrientId": 1008, "nutrientNumber": "208", "value": 45}]}]}
    """.utf8)
}

@Test(arguments: ["ml", "ML", " MLT "])
func millilitreServingIsAVolumeBasis(unit: String) throws {
    let food = try #require(try USDAFoodDataClient.parse(drinkReply(unit: unit)).first)
    #expect(food.isVolume)
    #expect(food.servingMilliliters == 240)
    #expect(food.servingGrams == nil)
    #expect(food.nutrientsPer100g["energyKcal"] == .known(45, .kcal))
}

@Test(arguments: ["g", "GRM"])
func gramServingIsAWeightBasis(unit: String) throws {
    let food = try #require(try USDAFoodDataClient.parse(drinkReply(unit: unit)).first)
    #expect(!food.isVolume)
    #expect(food.servingGrams == 240)
    #expect(food.servingMilliliters == nil)
}

@Test func volumeUnitWithoutASizeIsStillAVolumeBasis() throws {
    let food = try #require(try USDAFoodDataClient.parse(drinkReply(unit: "ml", size: "")).first)
    #expect(food.isVolume)
    #expect(food.servingMilliliters == nil)
}

@Test func unknownServingUnitIsReadAsWeightWithNoServing() throws {
    let food = try #require(try USDAFoodDataClient.parse(drinkReply(unit: "cup")).first)
    #expect(!food.isVolume)
    #expect(food.servingGrams == nil)
    #expect(food.servingMilliliters == nil)
}
