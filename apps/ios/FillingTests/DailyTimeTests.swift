import Testing
#if SWIFT_PACKAGE
@testable import Logic
#endif

@Test func runningTimeTruncatesToHundredths() {
    #expect(dailyTime(9) == "0:00.00")
    #expect(dailyTime(59_999) == "0:59.99")
    #expect(dailyTime(60_000) == "1:00.00")
    #expect(dailyTime(66_030) == "1:06.03")
    #expect(dailyTime(86_399_999) == "1439:59.99")
}
