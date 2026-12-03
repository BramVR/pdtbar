import Foundation
import os
import Testing
import PDTBarCore

@Suite("PDT API background detail refresh")
struct PDTAPIBackgroundDetailRefreshTests {
    @Test("A complete refresh reads every facet over GET with no tool discovery or per-holding lookups")
    func completeRefresh() throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript())
        let recorder = ProgressRecorder()

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: recorder.record)

        #expect(transport.scriptErrors.isEmpty)
        #expect(transport.unusedReplies.isEmpty)
        #expect(!transport.requests.contains { $0.url?.path == "/v1/symbol-quotes" })
        #expect(transport.requests.nonEmptyAllSatisfy { $0.httpMethod == "GET" && $0.url?.host == "api.portfoliodividendtracker.com" })
        #expect(result.outcome == .completed)
        #expect(result.failures.isEmpty)
        #expect(recorder.phases == BackgroundDetailRefreshPhase.allCases)

        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.asOf == "2026-06-22")
        #expect(saved.latestDetailFillOutcome == .completed)
        #expect(saved.latestCompleteDetailFillAsOf == "2026-06-22")
        #expect(saved.openHoldings.map(\.quoteId) == [9001, 9002, 9003, 9004, 9010, 9013])
        #expect(!saved.sectors.isEmpty)
        #expect(saved.xRayHoldings?.count == 3)
        #expect(!saved.incomeEvents.isEmpty)
        #expect(saved.incomeEvents.nonEmptyAllSatisfy { $0.quoteId != nil })
        #expect(Set(saved.priceSeries.map(\.quoteId)) == [9001, 9004])
        #expect(try summaryCard(result).cagr == "+9.4%")
        #expect(store.lastSyncFailure() == nil)
    }

    @Test("CAGR annualizes PDT's gain over the portfolio's own date bounds, read for the refresh day")
    func cagrReadsPortfolioBoundsThenGains() throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript())

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        let performance = try #require(sent(transport.requests, to: "/v1/portfolio/performance").first)
        #expect(query(performance, "dateFrom") == ["2026-06-22"])
        #expect(query(performance, "dateTo") == ["2026-06-22"])
        let gains = try #require(sent(transport.requests, to: "/v1/portfolio/gains").first)
        #expect(query(gains, "dateFrom") == ["2023-06-22"])
        #expect(query(gains, "dateTo") == ["2026-06-22"])
        #expect(transport.requests.nonEmptyAllSatisfy { $0.httpMethod == "GET" })
        #expect(result.outcome == .completed)
        let card = try summaryCard(result)
        #expect(card.cagr == "+9.4%")
        #expect(card.totalIncrease == "+31.0%")
    }

    @Test(
        "Each REST scenario's performance reply shows CAGR, says the period is too short, or leaves CAGR out",
        arguments: [
            ("full", "+9.4%" as String?, true),
            ("quiet-no-pressure", "Too short to annualize", true),
            ("concentration-pressure", nil, false),
        ]
    )
    func scenarioPerformance(scenario: String, cagr: String?, asksForGains: Bool) throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript(performanceFrom: scenario))

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(transport.scriptErrors.isEmpty)
        #expect(result.outcome == .completed)
        #expect(try summaryCard(result).cagr == cagr)
        #expect(!sent(transport.requests, to: "/v1/portfolio/gains").isEmpty == asksForGains)
    }

    @Test(
        "PDT's gain percentage reads the same as a numeric string or a JSON number",
        arguments: [#""0.31""#, "0.31"]
    )
    func gainsPercentageStringOrNumber(percentage: String) throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript([
            "GET /v1/portfolio/gains": ok(#"{"data":{"totalGainsPercentage":\#(percentage)},"meta":[]}"#),
        ]))

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(try summaryCard(result).cagr == "+9.4%")
    }

    @Test(
        "A missing, null, or non-numeric gain percentage leaves CAGR out without degrading the refresh",
        arguments: [#"{}"#, #"{"totalGainsPercentage":null}"#, #"{"totalGainsPercentage":"n/a"}"#]
    )
    func unreadableGainsPercentageIsQuiet(data: String) throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript([
            "GET /v1/portfolio/gains": ok(#"{"data":\#(data),"meta":[]}"#),
        ]))

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(sent(transport.requests, to: "/v1/portfolio/gains").count == 1)
        #expect(result.outcome == .completed)
        #expect(result.failures.isEmpty)
        #expect(try summaryCard(result).cagr == nil)
    }

    @Test(
        "Portfolio bounds that are missing, not plain days, or reversed send no gains request and leave CAGR out",
        arguments: [
            #"{}"#,
            #"{"oldestPortfolioDate":null,"latestPortfolioDate":"2026-06-22"}"#,
            #"{"oldestPortfolioDate":"2023-06-22","latestPortfolioDate":null}"#,
            #"{"oldestPortfolioDate":"2023-6-22","latestPortfolioDate":"2026-06-22"}"#,
            #"{"oldestPortfolioDate":"2023-06-22T00:00:00+00:00","latestPortfolioDate":"2026-06-22"}"#,
            #"{"oldestPortfolioDate":"2023-02-30","latestPortfolioDate":"2026-06-22"}"#,
            #"{"oldestPortfolioDate":20230622,"latestPortfolioDate":"2026-06-22"}"#,
            #"{"oldestPortfolioDate":"2023-06-22","latestPortfolioDate":"10000-01-01"}"#,
            #"{"oldestPortfolioDate":"2026-06-22","latestPortfolioDate":"2023-06-22"}"#,
        ]
    )
    func invalidBoundsSendNoGainsRequest(data: String) throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript([
            "GET /v1/portfolio/performance": ok(#"{"data":\#(data),"meta":[]}"#),
        ]))

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(sent(transport.requests, to: "/v1/portfolio/performance").count == 1)
        #expect(sent(transport.requests, to: "/v1/portfolio/gains").isEmpty)
        #expect(result.outcome == .completed)
        #expect(try summaryCard(result).cagr == nil)
    }

    @Test(
        "A failed performance or gains request degrades the refresh, names its endpoint, and shows no CAGR",
        arguments: [
            ("GET /v1/portfolio/performance" as ScriptedPDTHTTPTransport.Request, PDTAPIEndpoint.performance),
            ("GET /v1/portfolio/gains", .gains),
        ]
    )
    func performanceFailureDegrades(request: ScriptedPDTHTTPTransport.Request, endpoint: PDTAPIEndpoint) throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript([request: apiError(503, "SERVICE_UNAVAILABLE")]))

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(result.outcome == .degraded)
        #expect(result.failures.map(\.phase) == [.performance])
        #expect(result.failures.map(\.endpoint) == [endpoint])
        #expect(store.lastSyncFailure()?.endpoint == endpoint)
        #expect(try summaryCard(result).cagr == nil)
        #expect(sent(transport.requests, to: "/v1/portfolio/gains").isEmpty == (endpoint == .performance))
    }

    @Test("A failed required base throws, keeps the last good snapshot, and records the failure")
    func baseFailureKeepsLastGoodSnapshot() throws {
        let store = try seededStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport([holdingsRequest: apiError(503, "SERVICE_UNAVAILABLE")])

        #expect(throws: PDTAPIError.self) {
            try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })
        }

        #expect(transport.requests.count == 1)
        #expect(try store.loadPriorSnapshotResult().snapshot?.asOf == seededAsOf)
        #expect(store.lastSyncFailure() == PDTSyncFailure(
            phase: .baseHoldings,
            endpoint: .holdings,
            kind: .server(status: 503),
            requestCount: 1
        ))
    }

    @Test("A refresh that completes clears the failure an earlier refresh recorded")
    func completedRefreshClearsEarlierFailure() throws {
        let store = try seededStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        _ = try? refresh(ScriptedPDTHTTPTransport([holdingsRequest: apiError(503, "SERVICE_UNAVAILABLE")]), store: store)
            .refresh(cancellation: nil, progress: { _ in })
        #expect(store.lastSyncFailure() != nil)

        let result = try refresh(ScriptedPDTHTTPTransport(exchanges: try fullScript()), store: store)
            .refresh(cancellation: nil, progress: { _ in })

        #expect(result.outcome == .completed)
        #expect(store.lastSyncFailure() == nil)
    }

    @Test("A retried base failure persists the number of requests actually sent")
    func baseFailurePersistsRequestCount() throws {
        let store = try seededStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: Array(repeating: (holdingsRequest, apiError(503, "SERVICE_UNAVAILABLE")), count: 3))

        #expect(throws: PDTAPIError.server(status: 503, retryAfter: nil)) {
            try refresh(transport, store: store, maxAttempts: 3).refresh(cancellation: nil, progress: { _ in })
        }

        #expect(transport.requests.count == 3)
        #expect(store.lastSyncFailure()?.requestCount == 3)
    }

    @Test("A paged optional facet that fails after retries persists every request it sent")
    func optionalFailurePersistsRequestCount() throws {
        let store = try seededStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let unavailable = apiError(503, "SERVICE_UNAVAILABLE")
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript([
            "GET /v1/calendar-events?page=2": unavailable,
            "GET /v1/calendar-events?page=2": unavailable,
            "GET /v1/calendar-events?page=2": unavailable,
        ]))

        let result = try refresh(transport, store: store, maxAttempts: 3).refresh(cancellation: nil, progress: { _ in })

        let calendarRequests = transport.requests.filter { $0.url!.path == "/v1/calendar-events" }.count
        #expect(calendarRequests == 4)
        #expect(result.failures.map(\.requestCount) == [calendarRequests])
        #expect(store.lastSyncFailure()?.requestCount == calendarRequests)
    }

    @Test("A failed optional facet keeps its last good value and degrades the outcome")
    func optionalFailureKeepsLastGoodFacet() throws {
        let store = try seededStore { $0.sectors = [DistributionSummary(name: "last-good", percentage: 100, totalValue: Money(value: "1", currency: "EUR"))] }
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript(["GET /v1/portfolio/distributions": apiError(500, "SERVER_ERROR")]))

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(result.outcome == .degraded)
        #expect(result.failures.map(\.phase) == [.allocation])
        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.asOf == "2026-06-22")
        #expect(saved.sectors.map(\.name) == ["last-good"])
        #expect(saved.xRayHoldings?.count == 3)
        #expect(saved.latestDetailFillOutcome == .degraded)
        #expect(saved.latestCompleteDetailFillAsOf == seededAsOf)
        #expect(store.lastSyncFailure()?.endpoint == .distributions)
    }

    @Test("A rate limit longer than the retry budget ends the sync instead of stalling or asking PDT again")
    func longRateLimitEndsSync() throws {
        let store = try seededStore { $0.xRayHoldings = [XRayHoldingSummary(weight: 0.42)] }
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let seeded = try #require(try store.loadPriorSnapshotResult().snapshot)
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript(["GET /v1/x-ray?offset=0": rateLimited(retryAfter: "120")]))

        let result = try refresh(transport, store: store, maxAttempts: 3).refresh(cancellation: nil, progress: { _ in })

        #expect(transport.requests.filter { $0.url?.path == "/v1/x-ray" }.count == 1)
        #expect(transport.requests.last?.url?.path == "/v1/x-ray")
        #expect(result.outcome == .degraded)
        #expect(result.failures.map(\.kind) == [.rateLimited(retryAfterSeconds: 120)])
        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.xRayHoldings?.map(\.weight) == [0.42])
        #expect(saved.incomeEvents == seeded.incomeEvents)
        #expect(saved.priceSeries == seeded.priceSeries)
    }

    @Test("A short rate limit is retried and the refresh completes")
    func shortRateLimitRetries() throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: [("GET /v1/portfolio/distributions", rateLimited(retryAfter: "1"))] + (try fullScript()))

        let result = try refresh(transport, store: store, maxAttempts: 3)
            .refresh(cancellation: nil, progress: { _ in })

        #expect(result.outcome == .completed)
        #expect(transport.requests.filter { $0.url?.path == "/v1/portfolio/distributions" }.count == 2)
    }

    @Test("An auth outage skips every later phase and keeps the last good details")
    func outageSkipsLaterPhases() throws {
        let store = try seededStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let seeded = try #require(try store.loadPriorSnapshotResult().snapshot)
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript([
            "GET /v1/portfolio/distributions": apiError(401, "TOKEN_INVALID", details: #"{"reason":"expired"}"#),
        ]))

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(transport.requests.count == 2)
        #expect(Set(transport.requests.map { $0.url!.path }) == ["/v1/portfolio/holdings", "/v1/portfolio/distributions"])
        #expect(result.outcome == .degraded)
        #expect(result.failures.map(\.kind) == [.reconnect])
        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.xRayHoldings == seeded.xRayHoldings)
        #expect(saved.incomeEvents == seeded.incomeEvents)
        #expect(saved.priceSeries == seeded.priceSeries)
    }

    @Test("An auth outage in one price batch skips the remaining batches and keeps their last good prices")
    func priceOutageSkipsRemainingBatches() throws {
        let quoteIDs = Array(1...51)
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        _ = try refresh(
            ScriptedPDTHTTPTransport(exchanges: syntheticScript(quoteIDs: quoteIDs) + [priceBatch(firstQuoteID: 1, prices(quoteID: 1)), priceBatch(firstQuoteID: 51, prices(quoteID: 51))]),
            store: store,
            asOf: seededAsOf
        ).refresh(cancellation: nil, progress: { _ in })
        let transport = ScriptedPDTHTTPTransport(
            exchanges: syntheticScript(quoteIDs: quoteIDs) + [priceBatch(firstQuoteID: 1, apiError(401, "TOKEN_INVALID")), priceBatch(firstQuoteID: 51, apiError(401, "TOKEN_INVALID"))]
        )

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(transport.requests.filter { $0.url!.path == "/v1/prices/batch" }.count == 1)
        #expect(result.outcome == .degraded)
        #expect(result.failures.map(\.phase) == [.priceHistory])
        #expect(result.failures.map(\.kind) == [.reconnect])
        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.asOf == "2026-06-22")
        #expect(Set(saved.priceSeries.map(\.quoteId)) == [1, 51])
    }

    @Test("Cancelling mid-refresh, as an account switch does, commits nothing")
    func cancelCommitsNothing() throws {
        let store = try seededStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let cancellation = PDTCancellation()
        let transport = CancellingTransport(
            inner: ScriptedPDTHTTPTransport(exchanges: try fullScript()),
            cancelAtRequest: 7,
            cancellation: cancellation
        )

        #expect(throws: (any Error).self) {
            try refresh(transport, store: store).refresh(cancellation: cancellation, progress: { _ in })
        }

        #expect(transport.inner.requests.count == 7)
        #expect(try store.loadPriorSnapshotResult().snapshot?.asOf == seededAsOf)
    }

    @Test("Pagination stops at the page cap and degrades instead of looping")
    func paginationCapDegrades() throws {
        let store = try seededStore { $0.xRayHoldings = [XRayHoldingSummary(weight: 0.42)] }
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let endless = ok(#"{"data":{"items":[{"symbolName":"Loop","weight":1}],"hasMore":true}}"#)
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript(["GET /v1/x-ray?offset=0": endless, "GET /v1/x-ray?offset=1": endless]))

        let result = try refresh(transport, store: store, maxPages: 2).refresh(cancellation: nil, progress: { _ in })

        #expect(transport.requests.filter { $0.url!.path == "/v1/x-ray" }.count == 2)
        #expect(result.outcome == .degraded)
        #expect(try store.loadPriorSnapshotResult().snapshot?.xRayHoldings?.map(\.weight) == [0.42])
    }

    @Test("An empty page before the last page degrades instead of replacing income with a partial list")
    func emptyMidListPageDegrades() throws {
        let store = try seededStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let seeded = try #require(try store.loadPriorSnapshotResult().snapshot)
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript([
            "GET /v1/calendar-events?page=1": ok(#"{"data":[],"meta":{"currentPage":1,"lastPage":3}}"#),
        ]))

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(result.outcome == .degraded)
        #expect(result.failures.map(\.phase) == [.income])
        #expect(try store.loadPriorSnapshotResult().snapshot?.incomeEvents == seeded.incomeEvents)
    }

    @Test("A first X-ray page that times out on every attempt keeps the saved X-ray (#275)")
    func timedOutFirstXRayPageKeepsSavedXRay() throws {
        let store = try seededStore { $0.xRayHoldings = [XRayHoldingSummary(weight: 0.42)] }
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript([
            "GET /v1/x-ray?offset=0": .failure(.timedOut),
            "GET /v1/x-ray?offset=0": .failure(.timedOut),
            "GET /v1/x-ray?offset=0": .failure(.timedOut),
        ]))

        let result = try refresh(transport, store: store, maxAttempts: 3).refresh(cancellation: nil, progress: { _ in })

        #expect(transport.requests.filter { $0.url!.path == "/v1/x-ray" }.count == 3)
        #expect(result.outcome == .degraded)
        #expect(result.failures.map(\.phase) == [.xRay])
        #expect(result.failures.map(\.kind) == [.network(urlErrorCode: URLError.timedOut.rawValue)])
        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.asOf == "2026-06-22")
        #expect(saved.xRayHoldings?.map(\.weight) == [0.42])
        #expect(store.lastSyncFailure()?.phase == .xRay)
    }

    @Test("A first income page that times out on every attempt keeps the saved income (#275)")
    func timedOutFirstIncomePageKeepsSavedIncome() throws {
        let store = try seededStore {
            $0.incomeEvents = Array($0.incomeEvents.prefix(1))
            $0.dividendRowCount = 999
        }
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let seeded = try #require(try store.loadPriorSnapshotResult().snapshot)
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript([
            "GET /v1/calendar-events?page=1": .failure(.timedOut),
            "GET /v1/calendar-events?page=1": .failure(.timedOut),
            "GET /v1/calendar-events?page=1": .failure(.timedOut),
        ]))

        let result = try refresh(transport, store: store, maxAttempts: 3).refresh(cancellation: nil, progress: { _ in })

        #expect(transport.requests.filter { $0.url!.path == "/v1/calendar-events" }.count == 3)
        #expect(transport.requests.filter { $0.url!.path == "/v1/dividends" }.isEmpty)
        #expect(result.outcome == .degraded)
        #expect(result.failures.map(\.phase) == [.income])
        #expect(result.failures.map(\.endpoint) == [.calendarEvents])
        #expect(result.failures.map(\.kind) == [.network(urlErrorCode: URLError.timedOut.rawValue)])
        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.incomeEvents.count == 1)
        #expect(saved.incomeEvents == seeded.incomeEvents)
        #expect(saved.dividendRowCount == 999)
    }

    @Test("A later X-ray page that fails keeps the saved X-ray instead of the pages already read")
    func failedLaterXRayPageKeepsSavedXRay() throws {
        let store = try seededStore { $0.xRayHoldings = [XRayHoldingSummary(weight: 0.42)] }
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript(["GET /v1/x-ray?offset=2": .failure(.timedOut)]))

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(result.outcome == .degraded)
        #expect(result.failures.map(\.phase) == [.xRay])
        #expect(try store.loadPriorSnapshotResult().snapshot?.xRayHoldings?.map(\.weight) == [0.42])
    }

    @Test("Every page of a multi-page facet read in full replaces the saved X-ray")
    func completedMultiPageXRayReplacesSavedXRay() throws {
        let store = try seededStore { $0.xRayHoldings = [XRayHoldingSummary(weight: 0.42)] }
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript())

        let result = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        #expect(transport.requests.filter { $0.url!.path == "/v1/x-ray" }.count == 2)
        #expect(result.outcome == .completed)
        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.xRayHoldings?.count == 3)
        #expect(!(saved.xRayHoldings ?? []).contains { $0.weight == 0.42 })
    }

    @Test("A refresh cancelled before it starts clears the failure an earlier refresh recorded")
    func cancelBeforeStartClearsEarlierFailure() throws {
        let store = try seededStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        _ = try? refresh(ScriptedPDTHTTPTransport([holdingsRequest: apiError(503, "SERVICE_UNAVAILABLE")]), store: store)
            .refresh(cancellation: nil, progress: { _ in })
        #expect(store.lastSyncFailure() != nil)
        let cancelled = PDTCancellation()
        cancelled.cancel()
        let transport = ScriptedPDTHTTPTransport(exchanges: try fullScript())

        #expect(throws: PDTAPIError.cancelled) {
            try refresh(transport, store: store).refresh(cancellation: cancelled, progress: { _ in })
        }

        #expect(transport.requests.isEmpty)
        #expect(store.lastSyncFailure() == nil)
        #expect(try store.loadPriorSnapshotResult().snapshot?.asOf == seededAsOf)
    }

    @Test("A holding that crosses back into concentration clears its old read mark")
    func readStateResetsOnRecrossing() throws {
        let replies = syntheticScript(quoteIDs: [1, 2], weights: ["0.6", "0.4"]) + [priceBatch(firstQuoteID: 1, prices(quoteID: 1))]
        let probe = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: probe.directory) }
        let current = try refresh(ScriptedPDTHTTPTransport(exchanges: replies), store: probe)
            .refresh(cancellation: nil, progress: { _ in })
        let item = try #require(current.model.rankedAttentionItems.first { $0.holdingIdentity?.quoteId == 1 })

        var prior = try #require(try probe.loadPriorSnapshotResult().snapshot)
        prior.asOf = seededAsOf
        prior.openHoldings = prior.openHoldings.map { holding in
            var holding = holding
            holding.weight = holding.quoteId == 1 ? 0.19 : 0.81
            return holding
        }
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        _ = try store.commitCurrentSnapshot(prior)
        let readStore = PulseReadStore(directory: store.directory)
        try readStore.markRead(item.readFingerprint)

        let result = try refresh(ScriptedPDTHTTPTransport(exchanges: replies), store: store, readStore: readStore)
            .refresh(cancellation: nil, progress: { _ in })

        #expect(result.model.rankedAttentionItems.contains { $0.readFingerprint == item.readFingerprint })
        #expect(!(try readStore.load()).contains(item.readFingerprint))
    }

    @Test("A corrupt prior snapshot is surfaced in Data health and the refresh still commits")
    func corruptPriorSnapshotIsSurfaced() throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try Data("{".utf8).write(to: store.currentSnapshotPath)

        let result = try refresh(ScriptedPDTHTTPTransport(exchanges: try fullScript()), store: store)
            .refresh(cancellation: nil, progress: { _ in })

        #expect(result.outcome == .completed)
        #expect(result.pulse.priorSnapshotLoadStatus == .failed(.decode))
        #expect(result.model.facetSnapshots.dataHealth.cache.priorSnapshotStatus == .corrupt)
        #expect(result.model.portfolioGlance.priorSnapshotAsOf == nil)
        #expect(try store.loadPriorSnapshotResult().snapshot?.asOf == "2026-06-22")
    }

    @Test("Progress names every phase in order and counts price-history units across batches")
    func progressCountsPriceUnitsAcrossBatches() throws {
        let quoteIDs = Array(1...51)
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let recorder = ProgressRecorder()

        _ = try refresh(
            ScriptedPDTHTTPTransport(exchanges: syntheticScript(quoteIDs: quoteIDs) + [priceBatch(firstQuoteID: 1, prices(quoteID: 1)), priceBatch(firstQuoteID: 51, prices(quoteID: 51))]),
            store: store
        ).refresh(cancellation: nil, progress: recorder.record)

        #expect(recorder.phases == BackgroundDetailRefreshPhase.allCases)
        let priceUnits = recorder.values.filter { $0.phase == .priceHistory }.map { [$0.completedUnitCount, $0.totalUnitCount] }
        #expect(priceUnits == [[0, 51], [50, 51], [51, 51]])
    }

    @Test("Quitting before the commit keeps the prior snapshot and its read mark until a later refresh recrosses")
    func quitBeforeCommitKeepsReadMarkUntilRecrossing() throws {
        let replies = syntheticScript(quoteIDs: [1, 2], weights: ["0.6", "0.4"]) + [priceBatch(firstQuoteID: 1, prices(quoteID: 1))]
        let probe = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: probe.directory) }
        let current = try refresh(ScriptedPDTHTTPTransport(exchanges: replies), store: probe)
            .refresh(cancellation: nil, progress: { _ in })
        let alert = try #require(current.model.rankedAttentionItems.first { $0.holdingIdentity?.quoteId == 1 })

        var prior = try #require(try probe.loadPriorSnapshotResult().snapshot)
        prior.asOf = seededAsOf
        prior.openHoldings = prior.openHoldings.map { holding in
            var holding = holding
            holding.weight = holding.quoteId == 1 ? 0.19 : 0.81
            return holding
        }
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        _ = try store.commitCurrentSnapshot(prior)
        let readStore = PulseReadStore(directory: store.directory)
        try readStore.markRead(alert.readFingerprint)

        let quit = PDTCancellation()
        let transport = CancellingTransport(inner: ScriptedPDTHTTPTransport(exchanges: replies), cancelAtRequest: 2, cancellation: quit)
        #expect(throws: (any Error).self) {
            try refresh(transport, store: store, readStore: readStore).refresh(cancellation: quit, progress: { _ in })
        }

        #expect(try store.loadPriorSnapshotResult().snapshot?.asOf == seededAsOf)
        #expect(try readStore.load().contains(alert.readFingerprint))
        let relaunch = try #require(try PressureRunner.cachedPulse(snapshotStore: store, pulseReadStore: readStore, today: "2026-06-22"))
        #expect(!relaunch.model.rankedAttentionItems.contains { $0.id == alert.id })

        let next = try refresh(ScriptedPDTHTTPTransport(exchanges: replies), store: store, readStore: readStore)
            .refresh(cancellation: nil, progress: { _ in })

        #expect(next.model.rankedAttentionItems.contains { $0.readFingerprint == alert.readFingerprint })
        #expect(!(try readStore.load()).contains(alert.readFingerprint))
    }

    @Test("A completed refresh after a degraded one restores the facet and records a complete detail fill")
    func completedAfterDegradedRestoresFacet() throws {
        let store = try seededStore { $0.sectors = [DistributionSummary(name: "last-good", percentage: 100, totalValue: Money(value: "1", currency: "EUR"))] }
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let degradedScript = try fullScript(["GET /v1/portfolio/distributions": apiError(500, "SERVER_ERROR")])
        let degraded = try refresh(ScriptedPDTHTTPTransport(exchanges: degradedScript), store: store)
            .refresh(cancellation: nil, progress: { _ in })
        #expect(degraded.outcome == .degraded)
        #expect(try store.loadPriorSnapshotResult().snapshot?.latestCompleteDetailFillAsOf == seededAsOf)

        let repaired = try refresh(ScriptedPDTHTTPTransport(exchanges: try fullScript()), store: store)
            .refresh(cancellation: nil, progress: { _ in })

        #expect(repaired.outcome == .completed)
        #expect(repaired.failures.isEmpty)
        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.sectors.map(\.name) == ["information-technology", "communication-services", "financials", "health-care"])
        #expect(saved.latestDetailFillOutcome == .completed)
        #expect(saved.latestCompleteDetailFillAsOf == "2026-06-22")
        #expect(store.lastSyncFailure() == nil)
    }

    @Test(
        "A refresh without performance never carries a prior period forward",
        arguments: [
            ("GET /v1/portfolio/performance" as ScriptedPDTHTTPTransport.Request, ok(#"{"data":{},"meta":[]}"#), PDTBackgroundDetailRefreshOutcome.completed),
            ("GET /v1/portfolio/gains", apiError(503, "SERVICE_UNAVAILABLE"), .degraded),
        ]
    )
    func performanceIsNotCarriedForward(
        request: ScriptedPDTHTTPTransport.Request,
        reply: ScriptedPDTHTTPTransport.Reply,
        outcome: PDTBackgroundDetailRefreshOutcome
    ) throws {
        let store = try seededStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(try store.loadPriorSnapshotResult().snapshot?.performance?.cagr != nil)

        let result = try refresh(ScriptedPDTHTTPTransport(exchanges: try fullScript([request: reply])), store: store)
            .refresh(cancellation: nil, progress: { _ in })

        #expect(result.outcome == outcome)
        #expect(try store.loadPriorSnapshotResult().snapshot?.performance?.cagr == nil)
        #expect(try summaryCard(result).cagr == nil)
    }

    @Test("Closed, zero, negative, and unreadable holdings are filtered out and get no price request")
    func filteredHoldingsGetNoPriceRequest() throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(
            exchanges: syntheticScript(holdingsJSON: filteredHoldingsJSON) + [priceBatch(firstQuoteID: 1001, prices(quoteID: 1001))]
        )

        _ = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.openHoldings.map(\.quoteId) == [1001])
        #expect(saved.totalValue == Money(value: "500.00", currency: "EUR"))
        let priceRequests = transport.requests.filter { $0.url!.path == "/v1/prices/batch" }
        #expect(priceRequests.map { query($0, "symbolQuoteIds[]") } == [["1001"]])
    }

    @Test("A portfolio held in USD is totalled in USD on refresh")
    func nonEURPortfolioCurrencyOnRefresh() throws {
        let store = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = ScriptedPDTHTTPTransport(
            exchanges: syntheticScript(holdingsJSON: nonEURHoldingsJSON) + [("GET /v1/prices/batch", ok(#"{"data":{"prices":[]}}"#))]
        )

        _ = try refresh(transport, store: store).refresh(cancellation: nil, progress: { _ in })

        let saved = try #require(try store.loadPriorSnapshotResult().snapshot)
        #expect(saved.openHoldings.map(\.quoteId) == [6001, 6002])
        #expect(saved.totalValue == Money(value: "750.00", currency: "USD"))
    }
}

private let seededAsOf = "2026-06-21"

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

private func refresh(
    _ transport: any PDTHTTPTransport,
    store: SnapshotStore,
    readStore: PulseReadStore? = nil,
    asOf: String = "2026-06-22",
    maxAttempts: Int = 1,
    maxPages: Int = 50
) -> PDTAPIBackgroundDetailRefresh {
    PDTAPIBackgroundDetailRefresh(
        client: PDTAPIClient(
            transport: transport,
            tokenProvider: InMemoryPDTAPITokenProvider(token: PDTAPIToken("pdt_test_secret")),
            policy: PDTAPIRequestPolicy(maxAttempts: maxAttempts, maxPages: maxPages),
            sleeper: NoSleep()
        ),
        snapshotStore: store,
        pulseReadStore: readStore,
        asOf: asOf
    )
}

private func temporaryStore() throws -> SnapshotStore {
    try SnapshotStore.temporaryTestStore(prefix: "pdtbar-api-background-refresh-test")
}

private func seededStore(_ edit: (inout PortfolioSnapshot) -> Void = { _ in }) throws -> SnapshotStore {
    let store = try temporaryStore()
    _ = try refresh(ScriptedPDTHTTPTransport(exchanges: try fullScript()), store: store, asOf: seededAsOf)
        .refresh(cancellation: nil, progress: { _ in })
    var snapshot = try #require(try store.loadPriorSnapshotResult().snapshot)
    edit(&snapshot)
    _ = try store.commitCurrentSnapshot(snapshot)
    return store
}

private typealias Exchange = (ScriptedPDTHTTPTransport.Request, ScriptedPDTHTTPTransport.Reply)

private let holdingsRequest: ScriptedPDTHTTPTransport.Request = "GET /v1/portfolio/holdings"

private let performanceRequests: Set<ScriptedPDTHTTPTransport.Request> = ["GET /v1/portfolio/performance", "GET /v1/portfolio/gains"]

private func fullScript(
    performanceFrom scenario: String = "full",
    _ overrides: KeyValuePairs<ScriptedPDTHTTPTransport.Request, ScriptedPDTHTTPTransport.Reply> = [:]
) throws -> [Exchange] {
    let fixtures = packageRoot.appending(path: "docs/pdt/fixtures/api")
    let overridden = Set(overrides.map(\.key))
    let full = try ScriptedPDTHTTPTransport.fixtureReplies(scenario: "full", apiFixtures: fixtures)
        .filter { !$0.request.description.hasPrefix("GET /v1/symbol-quotes") && !performanceRequests.contains($0.request) }
    let performance = try ScriptedPDTHTTPTransport.fixtureReplies(scenario: scenario, apiFixtures: fixtures)
        .filter { performanceRequests.contains($0.request) }
    return (full + performance)
        .filter { !overridden.contains($0.request) }
        .map { ($0.request, .response(status: 200, body: $0.body)) }
        + overrides.map { ($0.key, $0.value) }
}

private func summaryCard(_ result: PDTBackgroundDetailRefreshResult) throws -> MenuRowPortfolioSummary {
    try #require(result.descriptor.sections.flatMap(\.rows).first { $0.id == "summary.performance" }?.portfolioSummary)
}

private func sent(_ requests: [URLRequest], to path: String) -> [URLRequest] {
    requests.filter { $0.url?.path == path }
}

private func syntheticScript(quoteIDs: [Int] = [], weights: [String]? = nil, holdingsJSON: String? = nil) -> [Exchange] {
    let weight = String(1.0 / Double(max(1, quoteIDs.count)))
    let rows = quoteIDs.enumerated().map { index, quoteID in
        #"{"symbolName":"Holding \#(quoteID)","symbolQuoteId":\#(quoteID),"symbolId":\#(quoteID + 1000),"currentPriceDate":"2026-06-22T23:59:59+00:00","portfolioWeight":"\#(weights?[index] ?? weight)","closedAt":null,"currentWorthLocal":{"value":"100.00","currency":"EUR"}}"#
    }
    let emptyPage = #"{"data":[],"meta":{"currentPage":1,"lastPage":1}}"#
    return [
        (holdingsRequest, ok(holdingsJSON ?? #"{"data":[\#(rows.joined(separator: ","))]}"#)),
        ("GET /v1/portfolio/distributions", ok(#"{"data":{"sectors":[],"assetTypes":[]}}"#)),
        ("GET /v1/x-ray", ok(#"{"data":{"items":[],"hasMore":false}}"#)),
        ("GET /v1/calendar-events", ok(emptyPage)),
        ("GET /v1/dividends", ok(emptyPage)),
        ("GET /v1/portfolio/performance", ok(#"{"data":{"oldestPortfolioDate":null,"latestPortfolioDate":null},"meta":[]}"#)),
    ]
}

private func priceBatch(firstQuoteID: Int, _ reply: ScriptedPDTHTTPTransport.Reply) -> Exchange {
    (ScriptedPDTHTTPTransport.Request(parsing: "GET /v1/prices/batch?symbolQuoteIds[]=\(firstQuoteID)")!, reply)
}

private func prices(quoteID: Int) -> ScriptedPDTHTTPTransport.Reply {
    ok(#"{"data":{"prices":[[{"date":"2026-06-22","closeAdjusted":"10.00","closeCurrency":"EUR","symbolQuoteId":\#(quoteID)}]]}}"#)
}

private func ok(_ body: String) -> ScriptedPDTHTTPTransport.Reply {
    .response(status: 200, body: Data(body.utf8))
}

private func apiError(_ status: Int, _ code: String, details: String = "{}") -> ScriptedPDTHTTPTransport.Reply {
    .response(status: status, body: Data(#"{"error":{"code":"\#(code)","message":"m","details":\#(details),"traceId":"t"}}"#.utf8))
}

private func rateLimited(retryAfter: String) -> ScriptedPDTHTTPTransport.Reply {
    .response(
        status: 429,
        body: Data(#"{"error":{"code":"RATE_LIMITED","message":"m","details":{},"traceId":"t"}}"#.utf8),
        headers: ["Retry-After": retryAfter]
    )
}

private func query(_ request: URLRequest, _ name: String) -> [String] {
    (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
        .filter { $0.name == name }
        .compactMap(\.value)
}

private let filteredHoldingsJSON = #"""
{"data":[
  {"symbolName":"Closed Co","symbolQuoteId":1002,"symbolId":5002,"currentPriceDate":"2026-06-21T21:59:00+00:00","currentWorthLocal":{"value":"0.00","currency":"EUR"},"portfolioWeight":0.10,"closedAt":"2026-06-01T00:00:00+00:00"},
  {"symbolName":"Open Public Co","symbolQuoteId":1001,"symbolId":5001,"currentPriceDate":"2026-06-22T21:59:00+00:00","currentWorth":{"value":"500.00","currency":"EUR"},"currentWorthLocal":{"value":"500.00","currency":"EUR"},"portfolioWeight":0.25,"closedAt":null},
  {"symbolName":"Zero Worth","symbolQuoteId":1003,"symbolId":5003,"currentPriceDate":"2026-06-22T21:59:00+00:00","currentWorthLocal":{"value":"0.00","currency":"EUR"},"portfolioWeight":0.05,"closedAt":null},
  {"symbolName":"Negative Worth","symbolQuoteId":1005,"symbolId":5005,"currentPriceDate":"2026-06-22T21:59:00+00:00","currentWorthLocal":{"value":"-10.00","currency":"EUR"},"portfolioWeight":0.05,"closedAt":null}
]}
"""#

private let nonEURHoldingsJSON = #"""
{"data":[
  {"symbolName":"US Portfolio Holding","symbolQuoteId":6001,"symbolId":7001,"currentPriceDate":"2026-06-22T21:59:00+00:00","currentPriceLocal":{"value":"100.00","currency":"USD"},"currentExchangeRate":0.8,"currentWorth":{"value":"400.00","currency":"EUR"},"currentWorthLocal":{"value":"500.00","currency":"USD"},"portfolioWeight":0.67,"closedAt":null},
  {"symbolName":"Second US Portfolio Holding","symbolQuoteId":6002,"symbolId":7002,"currentPriceDate":"2026-06-22T21:59:00+00:00","currentPriceLocal":{"value":"25.00","currency":"USD"},"currentWorth":{"value":"250.00","currency":"USD"},"currentWorthLocal":{"value":"250.00","currency":"USD"},"portfolioWeight":0.33,"closedAt":null}
]}
"""#

private struct NoSleep: PDTAPISleeper {
    func sleep(seconds _: TimeInterval, cancellation _: PDTCancellation?) throws {}
}

private final class CancellingTransport: PDTHTTPTransport, @unchecked Sendable {
    let inner: ScriptedPDTHTTPTransport
    private let cancelAtRequest: Int
    private let cancellation: PDTCancellation

    init(inner: ScriptedPDTHTTPTransport, cancelAtRequest: Int, cancellation: PDTCancellation) {
        self.inner = inner
        self.cancelAtRequest = cancelAtRequest
        self.cancellation = cancellation
    }

    func send(_ request: URLRequest, cancellation: PDTCancellation?) throws -> (Data, HTTPURLResponse) {
        let reply = try inner.send(request, cancellation: cancellation)
        if inner.requests.count == cancelAtRequest {
            self.cancellation.cancel()
        }
        return reply
    }
}

private final class ProgressRecorder: Sendable {
    private let recorded = OSAllocatedUnfairLock<[BackgroundDetailRefreshProgress]>(initialState: [])

    var values: [BackgroundDetailRefreshProgress] { recorded.withLock { $0 } }

    var phases: [BackgroundDetailRefreshPhase] {
        values.map(\.phase).reduce(into: []) { phases, phase in
            if phases.last != phase {
                phases.append(phase)
            }
        }
    }

    func record(_ progress: BackgroundDetailRefreshProgress) {
        recorded.withLock { $0.append(progress) }
    }
}
