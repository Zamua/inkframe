import Testing
@testable import InkframeCore

/// Feeds events from the start of a scan; returns where it ends up and every
/// effect on the way.
private func scan(_ events: [FrameScan.Event]) -> (FrameScan, [FrameScan.Effect]) {
    events.reduce((FrameScan.searching, [FrameScan.Effect]())) { sofar, event in
        let (state, effects) = sofar.0.next(event)
        return (state, sofar.1 + effects)
    }
}

@Suite struct FrameScanTests {
    @Test func aFrameFoundAndWrittenDeliversTheOperationsResult() {
        let (state, effects) = scan([.detected(.oneFrame), .connected, .operationEnded])
        #expect(state == .ended)
        #expect(effects == [.announceFound, .connect, .startOperation, .endSession(nil), .deliverResult])
    }

    @Test func aSessionEndingMidWriteStillDeliversTheOperationsResult() {
        let (state, effects) = scan([.detected(.oneFrame), .connected, .sessionEnded])
        #expect(state == .running)
        #expect(!effects.contains(.deliverNothing))
        let (end, last) = state.next(.operationEnded)
        #expect(end == .ended)
        #expect(last.contains(.deliverResult))
    }

    @Test(arguments: [[FrameScan.Event.sessionEnded], [.detected(.oneFrame), .sessionEnded]])
    func aSessionEndingBeforeTheOperationDeliversNothing(_ events: [FrameScan.Event]) {
        let (state, effects) = scan(events)
        #expect(state == .ended)
        #expect(effects.last == .deliverNothing)
    }

    @Test func aFailedConnectionEndsTheScanSayingTheFrameWasLost() {
        let (state, effects) = scan([.detected(.oneFrame), .connectFailed])
        #expect(state == .ended)
        #expect(effects.suffix(2) == [.endSession(.lostTheFrame), .deliverNothing])
    }

    @Test func aTagThatIsNotAFrameEndsTheScan() {
        #expect(scan([.detected(.notAFrame)]) == (.ended, [.endSession(.notAFrame), .deliverNothing]))
    }

    @Test func severalTagsKeepTheScanLooking() {
        #expect(scan([.detected(.several)]) == (.searching, [.restartPolling]))
    }

    @Test func theSearchHintShowsOnlyWhileNoFrameIsInSight() {
        #expect(scan([.searchHintDue]).1 == [.showSearchHint])
        #expect(!scan([.detected(.oneFrame), .searchHintDue]).1.contains(.showSearchHint))
        #expect(!scan([.detected(.oneFrame), .connected, .searchHintDue]).1.contains(.showSearchHint))
    }

    @Test func theResultIsDeliveredOnce() {
        let (state, effects) = scan([.detected(.oneFrame), .connected, .operationEnded, .sessionEnded,
                                     .operationEnded, .detected(.oneFrame)])
        #expect(state == .ended)
        #expect(effects.filter { $0 == .deliverResult || $0 == .deliverNothing } == [.deliverResult])
    }
}
