import Foundation

func dailyTime(_ milliseconds: UInt64) -> String {
    let hundredths = milliseconds / 10
    return String(format: "%llu:%02llu.%02llu", hundredths / 6_000, hundredths / 100 % 60, hundredths % 100)
}
