import Testing

@Suite struct TranslationCompletionTests {
    @Test func batchesWaitAndSelectFirstSavedInRequestOrder() {
        let batch = TranslationCompletion(isBatch: true)
        let first = TranslationCompletion.Result(itemId: "first", fileId: "first-translation")
        let second = TranslationCompletion.Result(itemId: "second", fileId: "second-translation")
        batch.admit("first")
        batch.admit("cancelled")
        batch.admit("second")

        #expect(batch.finish("rejected") == nil)
        #expect(batch.finish("second", result: second) == nil)
        #expect(batch.finish("cancelled") == nil)
        #expect(batch.finish("first", result: first) == .init(first: first, saved: 2, total: 3, isBatch: true))
        #expect(batch.finish("first", result: first) == nil)
    }

    @Test func requestsWithNoSavedOutputDoNotNotify() {
        let batch = TranslationCompletion(isBatch: true)
        batch.admit("failed")
        batch.admit("cancelled")
        #expect(batch.finish("failed") == nil)
        #expect(batch.finish("cancelled") == nil)
    }

    @Test func independentSingleRequestsAreNotGrouped() {
        let result = TranslationCompletion.Result(itemId: "paper", fileId: "translation")
        let request = TranslationCompletion(isBatch: false)
        let retry = TranslationCompletion(isBatch: false)
        request.admit("paper")
        retry.admit("paper")
        #expect(request.finish("paper") == nil)
        #expect(retry.finish("paper", result: result) == .init(first: result, saved: 1, total: 1, isBatch: false))
    }
}
