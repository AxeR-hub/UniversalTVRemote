struct AndroidTVTextSync {
    private(set) var draft: String
    private var baseline: String
    private var reported: String
    private var editedAt: Double = -.infinity
    private var sentAt: Double = -.infinity
    private var pending: String?
    private var attemptedCorrection: String?
    private var receivedSinceSend = false

    init(text: String) {
        draft = text
        baseline = text
        reported = text
    }

    mutating func edit(_ text: String, at time: Double) {
        guard text != draft else { return }
        draft = text
        editedAt = time
        attemptedCorrection = nil
    }

    mutating func receive(_ text: String, at time: Double) {
        if text != reported {
            reported = text
            if pending != nil {
                receivedSinceSend = true
            } else {
                if draft == baseline { draft = text }
                baseline = text
            }
        }

        guard let pending else { return }
        if reported == pending {
            baseline = pending
            self.pending = nil
        } else if time - sentAt >= 0.55 {
            // Without a new report there is nothing to replay safely. A partial
            // report can be used once, after it has had time to settle.
            baseline = receivedSinceSend ? reported : pending
            self.pending = nil
            if receivedSinceSend {
                if attemptedCorrection == draft {
                    baseline = pending
                } else {
                    attemptedCorrection = draft
                }
            }
        }
    }

    func nextUpdate(at time: Double) -> (previous: String, target: String)? {
        guard pending == nil, draft != baseline, time - editedAt >= 0.24 else { return nil }
        return (baseline, draft)
    }

    mutating func didSend(_ text: String, at time: Double) {
        pending = text
        sentAt = time
        receivedSinceSend = false
    }
}
