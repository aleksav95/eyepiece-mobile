import Testing
@testable import TinkerglassCore

func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
func bytes(_ hex: String) -> [UInt8] {
    var out = [UInt8](), s = Substring(hex)
    while s.count >= 2 { out.append(UInt8(s.prefix(2), radix: 16)!); s = s.dropFirst(2) }
    return out
}

/// A goggles -> phone record, built from bridge.h's layout (independently of the reader).
func rec(_ tag: String, _ fields: [Any]) -> [UInt8] {
    var body = [UInt8]()
    for f in fields {
        switch f {
        case let v as UInt32: body.appendBE(v)
        case let v as UInt64: body.appendBE(v)
        case let v as [UInt8]: body.append(contentsOf: v)
        case let v as String: body.append(contentsOf: Array(v.utf8))
        default: fatalError("field \(f)")
        }
    }
    return Wire.record(tag, body)
}

func info(nonce: UInt32, w: UInt32 = 1920, h: UInt32 = 1080, fps: UInt32 = 60, version: UInt32 = Wire.version) -> [UInt8] {
    rec("INFO", [version, nonce, w, h, fps, UInt32(1)])
}

@Suite struct WireEncoding {
    // Expected bytes come from mods/screencast/web/wire.ts (the PC client), run with tsx.
    @Test func helloMatchesTheTypeScriptClient() {
        #expect(hex(Wire.hello(nonce: 0xdead_beef, pixelFormat: .h264)) == "0000001848454c4f00000005deadbeef000000010000000000000000")
        #expect(hex(Wire.hello(nonce: 7, pixelFormat: .bridgeDefault)) == "0000001848454c4f0000000500000007000000000000000000000000")
    }

    @Test func pingAndQuitMatchTheTypeScriptClient() {
        #expect(hex(Wire.ping(pcMicros: 1_234_567_890_123)) == "0000000c50494e470000011f71fb04cb")
        #expect(hex(Wire.quit()) == "0000000451554954")
    }

    @Test func nonceIsNeverZero() {
        for _ in 0..<1000 { #expect(Wire.newNonce() != 0) }
    }
}

@Suite struct WireReading {
    @Test func readsEveryRecordTypeAfterItsInfo() throws {
        let r = RecordReader(nonce: 42)
        let stream = info(nonce: 42)
            + rec("FRAM", [UInt64(1_000_000), UInt32(0), [0, 0, 0, 1, 0x65, 0x88] as [UInt8]])
            + rec("PONG", [UInt64(5), UInt64(9)])
            + rec("STAT", [UInt64(7), UInt32(1000), UInt32(60), UInt32(59), UInt32(1), UInt32(0), UInt32(123_456),
                           UInt32(800), UInt32(90_000), UInt32(2), UInt32(1500), UInt32(4000)])
            + rec("DONE", ["the bridge was stopped"])
        let got = try r.push(stream)
        #expect(got.count == 5)
        #expect(got[0] == .info(StreamInfo(version: 5, width: 1920, height: 1080, fps: 60, pixelFormat: 1)))
        #expect(got[1] == .frame(ptsMicros: 1_000_000, seq: 0, data: [0, 0, 0, 1, 0x65, 0x88]))
        #expect(got[2] == .pong(pcMicros: 5, deviceMicros: 9))
        guard case .stat(let s) = got[3] else { Issue.record("not a STAT"); return }
        #expect(s.intervalMs == 1000 && s.sent == 59 && s.dropped == 1 && s.bytes == 123_456 && s.lagMicros == 1500 && s.writeMaxMicros == 4000)
        #expect(got[4] == .done(reason: "the bridge was stopped"))
        #expect(r.skipped == 0)
    }

    @Test func skipsAnEarlierSessionsBytesAndAStaleInfo() throws {
        let r = RecordReader(nonce: 2)
        let stale = Array(repeating: UInt8(0xAB), count: 37) + info(nonce: 1) + rec("FRAM", [UInt64(1), UInt32(9), [1, 2] as [UInt8]])
        let stream = stale + info(nonce: 2) + rec("FRAM", [UInt64(2), UInt32(0), [3] as [UInt8]])
        let got = try r.push(stream)
        #expect(got.count == 2)
        #expect(got[1] == .frame(ptsMicros: 2, seq: 0, data: [3]))
        #expect(r.skipped == stale.count)
    }

    @Test func handlesAnySplitOfTheStream() throws {
        let stream = [UInt8](repeating: 0, count: 5) + info(nonce: 77)
            + rec("FRAM", [UInt64(10), UInt32(0), [UInt8](repeating: 7, count: 300)])
            + rec("FRAM", [UInt64(20), UInt32(1), [UInt8](repeating: 8, count: 3)])
        let whole = try RecordReader(nonce: 77).push(stream)
        for chunk in [1, 2, 3, 7, 16, 17, 64] {
            let r = RecordReader(nonce: 77)
            var got = [Incoming]()
            var i = 0
            while i < stream.count {
                got += try r.push(stream[i..<min(i + chunk, stream.count)])
                i += chunk
            }
            #expect(got == whole, "chunks of \(chunk)")
            #expect(r.skipped == 5)
        }
    }

    @Test func ignoresUnknownAndShortRecords() throws {
        let r = RecordReader(nonce: 3)
        let got = try r.push(info(nonce: 3) + rec("WHAT", [UInt32(1)]) + rec("PONG", [UInt32(1)]) + rec("DONE", ["x"]))
        #expect(got.count == 2)
        #expect(got[1] == .done(reason: "x"))
    }

    @Test func refusesABogusLength() {
        let r = RecordReader(nonce: 4)
        var bad = info(nonce: 4)
        bad.appendBE(UInt32(Wire.maxRecord + 1))
        bad += Array("FRAM".utf8)
        #expect(throws: WireError.self) { try r.push(bad) }
    }

    @Test func waitsForTheRestOfARecord() throws {
        let r = RecordReader(nonce: 5)
        let frame = rec("FRAM", [UInt64(1), UInt32(0), [UInt8](repeating: 1, count: 100)])
        #expect(try r.push(info(nonce: 5) + frame.prefix(50)).count == 1)
        #expect(try r.push(frame.dropFirst(50)).count == 1)
    }

    @Test func anotherVersionIsNotOurInfo() throws {
        let r = RecordReader(nonce: 6)
        #expect(try r.push(info(nonce: 6, version: 4)).isEmpty)
    }

    @Test func aRefusalBeforeAnyInfoIsReported() throws {
        let r = RecordReader(nonce: 8)
        let refusal = rec("DONE", ["another PC is already casting: one at a time"])
        #expect(try r.push(refusal.prefix(10)).isEmpty)               // not complete yet
        #expect(try r.push(refusal.dropFirst(10)) == [.done(reason: "another PC is already casting: one at a time")])
    }

    @Test func aDoneAfterOtherBytesIsAnEarlierSessionsOnUSB() throws {
        let r = RecordReader(nonce: 9, doneBeforeInfo: false)
        #expect(try r.push(rec("DONE", ["old"]) + info(nonce: 9)).count == 1)   // only the INFO
        let t = RecordReader(nonce: 9)
        #expect(try t.push([0xAB] + rec("DONE", ["old"]) + info(nonce: 9)).count == 1) // stale: not at the start
    }

    @Test func aPongBeforeTheRefusalIsSkipped() throws {
        let r = RecordReader(nonce: 10)
        #expect(try r.push(rec("PONG", [UInt64(1), UInt64(2)]) + rec("DONE", ["the bridge was stopped"]))
                == [.done(reason: "the bridge was stopped")])
        let t = RecordReader(nonce: 10)
        #expect(try t.push(rec("PONG", [UInt64(1), UInt64(2)]) + info(nonce: 10)).count == 1)  // then the INFO as usual
    }
}
