import Testing
@testable import TinkerglassViewer

/// The same limits as the goggles' (mods/network/src/net_config.c, net_cfg_check), said before sending.
@MainActor @Suite struct SetupForm {
    @Test func names() {
        #expect(SetupModel.problem(name: "Home Net", password: "") == nil)
        #expect(SetupModel.problem(name: "Café ☕", password: "12345678") == nil)
        #expect(SetupModel.problem(name: String(repeating: "a", count: 32), password: "") == nil)
        for bad in ["", String(repeating: "a", count: 33), String(repeating: "☕", count: 11), "a\"b", "a\\b", "a\nmode=join"] {
            #expect(SetupModel.problem(name: bad, password: "") != nil, "\(bad)")
        }
    }

    @Test func passwords() {
        for good in ["", "12345678", String(repeating: "x", count: 63), "with space & ~symbols!"] {
            #expect(SetupModel.problem(name: "Home", password: good) == nil, "\(good)")
        }
        for bad in ["1234567", String(repeating: "x", count: 64), "quote\"quote", "back\\slash", "blåbærsyltetøy"] {
            #expect(SetupModel.problem(name: "Home", password: bad) != nil, "\(bad)")
        }
    }

    @Test func theCodeIsSixDigitsHoweverItIsTyped() {
        #expect(SetupModel.digits("482 913") == "482913")
        #expect(SetupModel.digits("4829137") == "482913")
        #expect(SetupModel.digits("a4b٣8") == "48")
    }
}
