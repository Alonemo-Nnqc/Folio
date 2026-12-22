final class TranslationCompletion {
    struct Result: Equatable {
        let itemId: String
        let fileId: String
    }

    struct Summary: Equatable {
        let first: Result
        let saved: Int
        let total: Int
        let isBatch: Bool
    }

    private var pending: Set<String> = []
    private var order: [String] = []
    private var saved: [String: Result] = [:]

    let isBatch: Bool

    init(isBatch: Bool) {
        self.isBatch = isBatch
    }

    func admit(_ itemId: String) {
        if pending.insert(itemId).inserted { order.append(itemId) }
    }

    func finish(_ itemId: String, result: Result? = nil) -> Summary? {
        guard pending.remove(itemId) != nil else { return nil }
        saved[itemId] = result
        guard pending.isEmpty, let firstId = order.first(where: { saved[$0] != nil }),
              let first = saved[firstId] else { return nil }
        return Summary(first: first, saved: saved.count, total: order.count, isBatch: isBatch)
    }
}
