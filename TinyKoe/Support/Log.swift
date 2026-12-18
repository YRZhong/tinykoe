import os

enum Log {
    static let app = Logger(subsystem: "sb.moe.tinykoe", category: "app")
    static let asr = Logger(subsystem: "sb.moe.tinykoe", category: "asr")
    static let audio = Logger(subsystem: "sb.moe.tinykoe", category: "audio")
    static let input = Logger(subsystem: "sb.moe.tinykoe", category: "input")
    static let context = Logger(subsystem: "sb.moe.tinykoe", category: "context")
}
