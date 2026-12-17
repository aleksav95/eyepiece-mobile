import Testing
@testable import TinkerglassCore

@Suite struct H264Framing {
    let sps: [UInt8] = [0x67, 0x64, 0x00, 0x28, 0xAC]
    let pps: [UInt8] = [0x68, 0xEE, 0x3C, 0x80]
    let idr: [UInt8] = [0x65, 0x88, 0x84, 0x00, 0x10]
    let p: [UInt8] = [0x41, 0x9A, 0x02]

    var keyAU: [UInt8] { [0, 0, 0, 1, 0x09, 0xF0] + [0, 0, 0, 1] + sps + [0, 0, 1] + pps + [0, 0, 0, 1] + idr }

    @Test func splitsOnThreeAndFourByteStartCodes() {
        let units = H264.nalUnits(keyAU).map(Array.init)
        #expect(units == [[0x09, 0xF0], sps, pps, idr])
    }

    @Test func findsParameterSetsAndKeyFrames() {
        #expect(H264.parameterSets(keyAU) == .init(sps: sps, pps: pps))
        #expect(H264.isKeyFrame(keyAU))
        let pAU = [0, 0, 0, 1] + p
        #expect(!H264.isKeyFrame(pAU))
        #expect(H264.parameterSets(pAU) == nil)
    }

    @Test func avccLeavesOutParameterSetsAndAUDs() {
        #expect(H264.avcc(keyAU) == [0, 0, 0, 5] + idr)
        #expect(H264.avcc([0, 0, 1] + p + [0, 0, 1, 0x06, 0x05]) == [0, 0, 0, 3] + p + [0, 0, 0, 2, 0x06, 0x05])
    }

    @Test func keepsZerosInsideAUnitAndHandlesGarbage() {
        // 0x00 0x00 0x03 is emulation prevention: part of the unit
        #expect(H264.nalUnits([0, 0, 1, 0x41, 0, 0, 3, 1]).map(Array.init) == [[0x41, 0, 0, 3, 1]])
        #expect(H264.nalUnits([1, 2, 3]).isEmpty)
        #expect(H264.nalUnits([]).isEmpty)
    }
}

@Suite struct Queue {
    func au(_ seq: UInt32, key: Bool) -> AccessUnit {
        AccessUnit(data: [UInt8(seq & 0xff)], ptsMicros: UInt64(seq), seq: seq, isKey: key, receivedMicros: 0)
    }

    @Test func waitsForAKeyFrameFirst() {
        var q = AuQueue(capacity: 4)
        let a = q.push(au(0, key: false)), b = q.push(au(1, key: true)), c = q.push(au(2, key: false))
        #expect(!a && b && c)
        let first = q.pop(), second = q.pop(), third = q.pop()
        #expect(first?.seq == 1 && second?.seq == 2 && third == nil)
        #expect(q.dropped == 1)
    }

    @Test func aKeyFrameDiscardsWhatIsQueued() {
        var q = AuQueue(capacity: 4)
        q.push(au(0, key: true)); q.push(au(1, key: false)); q.push(au(2, key: false))
        q.push(au(3, key: true))
        let only = q.pop()
        #expect(q.isEmpty && only?.seq == 3)
        #expect(q.dropped == 3)
    }

    @Test func overflowDropsToTheNextKeyFrame() {
        var q = AuQueue(capacity: 2)
        q.push(au(0, key: true)); q.push(au(1, key: false))
        let full = q.push(au(2, key: false))         // full: empty it, wait for a key
        #expect(!full && q.isEmpty && q.waitingForKey)
        let p = q.push(au(3, key: false)), k = q.push(au(4, key: true))
        #expect(!p && k)
        #expect(q.dropped == 4)
    }

    @Test func resyncWaitsForAKey() {
        var q = AuQueue()
        q.push(au(0, key: true))
        q.resync()
        let pushed = q.push(au(1, key: false))
        #expect(q.isEmpty && q.waitingForKey && !pushed)
    }
}

@Suite struct Clocks {
    @Test func theShortestRoundTripWins() {
        var c = ClockSync(window: 10)
        // the device clock is local + 1_000_000
        c.add(pcMicros: 100, deviceMicros: 1_000_100 + 400, nowMicros: 100 + 900)   // asymmetric slow trip
        c.add(pcMicros: 5000, deviceMicros: 1_005_000 + 10, nowMicros: 5000 + 20)   // fast trip
        #expect(c.bestRttMicros == 20)
        #expect(c.offsetMicros == 1_000_000)
        // a frame stamped by the device 30 ms before "now"
        #expect(c.ageMicros(ofDeviceStamp: 1_000_000 + 70_000, at: 100_000) == 30_000)
    }

    @Test func noOffsetWithoutAPong() {
        #expect(ClockSync().ageMicros(ofDeviceStamp: 5, at: 10) == nil)
    }

    @Test func percentiles() {
        var s = LatencyStats(capacity: 100)
        for v in 1...100 { s.add(Double(v)) }
        #expect(s.percentile(0.5) == 50)
        #expect(s.percentile(0.95) == 95)
        for _ in 0..<100 { s.add(7) }               // the ring forgets old samples
        #expect(s.percentile(0.95) == 7)
    }

    @Test func rateMeterCountsTheLastSecond() {
        var m = RateMeter()
        for i in 0..<60 { m.add(bytes: 25_000, at: UInt64(i) * 16_666) }
        let r = m.rates(at: 999_999)
        #expect(r.perSecond == 60)
        #expect(abs(r.mbit - 12) < 0.001)
        let later = m.rates(at: 3_000_000)
        #expect(later.perSecond == 0)
    }
}

@Suite struct DiscoveryMaths {
    @Test func parsesAReplyOnlyFromTheHostItNames() {
        let reply = Array("TGD! 192.168.4.1 47800\n".utf8)
        #expect(Discovery.parseReply(reply) == .init(host: "192.168.4.1", port: 47800))
        #expect(Discovery.parseReply(reply, from: "192.168.4.1") != nil)
        #expect(Discovery.parseReply(reply, from: "192.168.4.9") == nil)
    }

    @Test func refusesMalformedReplies() {
        for s in ["TGD! 192.168.4.1 47800", "TGD! 192.168.4.1 0\n", "TGD! 192.168.4.1 70000\n", "TGD! 192.168.04.1 47800\n",
                  "TGD! 192.168.4 47800\n", "TGD? 192.168.4.1 47800\n", "TGD! 192.168.4.1 +47\n", "TGD!  192.168.4.1 47800\n"] {
            #expect(Discovery.parseReply(Array(s.utf8)) == nil, "\(s)")
        }
    }

    @Test func sweepsNearestFirstWithinTheNetwork() {
        let addr = Discovery.ipv4("192.168.1.10")!, mask = Discovery.ipv4("255.255.255.0")!
        let s = Discovery.sweep(address: addr, netmask: mask).map(Discovery.dotted)
        #expect(Array(s.prefix(4)) == ["192.168.1.11", "192.168.1.9", "192.168.1.12", "192.168.1.8"])
        #expect(s.count == 253)                                  // 254 hosts minus our own
        #expect(!s.contains("192.168.1.0") && !s.contains("192.168.1.255") && !s.contains("192.168.1.10"))
        #expect(Discovery.broadcast(address: addr, netmask: mask).map(Discovery.dotted) == "192.168.1.255")
    }

    @Test func doesNotSweepLargeOrOddNetworks() {
        let addr = Discovery.ipv4("10.0.0.5")!
        #expect(Discovery.sweep(address: addr, netmask: Discovery.ipv4("255.255.252.0")!).count == 1021)   // a /22: yes
        #expect(Discovery.sweep(address: addr, netmask: Discovery.ipv4("255.255.248.0")!).isEmpty)          // a /21: no
        #expect(Discovery.sweep(address: addr, netmask: Discovery.ipv4("255.0.255.0")!).isEmpty)            // not contiguous
    }
}

@Suite struct Retrying {
    @Test func threeAttemptsThenGiveUp() {
        var p = ReconnectPolicy()
        let delays = (0..<4).map { _ in p.nextDelay() }
        #expect(delays == [1, 2, 4, nil])
        p.sessionDeliveredVideo()
        let again = p.nextDelay()
        #expect(again == 1)
    }

    @Test func finalReasonsAreNotRetried() {
        #expect(Problem.isFinal("another PC is already casting: one at a time"))
        #expect(Problem.isFinal("the bridge was stopped"))
        #expect(!Problem.isFinal("connection refused"))
        #expect(Problem.explain("another PC is already casting: one at a time").contains("one viewer at a time"))
    }
}
