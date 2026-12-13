import Foundation
import Testing
@testable import TestRunner

/// Runs `script` with bash in place of QEMU. Bash, not sh, for `read -t`.
private func run(_ script: String, input: String? = nil, timeout: Int = 10) throws -> QEMURun {
    try QEMURun(
        command: ["bash", "-c", script],
        input: input.map { Data($0.utf8) },
        timeout: .seconds(timeout),
    )
}

@Test func `input is sent once the suite asks for it`() throws {
    let result = try run("""
        printf 'SUITE START Echo\\r\\nSUITE WAITING FOR INPUT\\r\\n'
        read -r line
        printf 'TEST PASS got %s\\r\\nSUITE DONE 1/1\\r\\n' "$line"
        """, input: "hello\n")
    #expect(result.output.contains("TEST PASS got hello"))
    #expect(!result.timedOut)
}

@Test func `input isn't sent before the suite asks`() throws {
    let result = try run("""
        printf 'SUITE START Echo\\r\\n'
        if read -r -t 1 early; then printf 'EARLY %s\\r\\n' "$early"; fi
        printf 'SUITE WAITING FOR INPUT\\r\\n'
        read -r line
        printf 'LATE %s\\r\\n' "$line"
        """, input: "hello\n")
    #expect(!result.output.contains("EARLY"))
    #expect(result.output.contains("LATE hello"))
}

@Test func `without input, standard input is closed`() throws {
    let result = try run("""
        printf 'SUITE WAITING FOR INPUT\\r\\n'
        if read -r line; then printf 'GOT %s\\r\\n' "$line"; else printf 'CLOSED\\r\\n'; fi
        """)
    #expect(result.output.contains("CLOSED"))
    #expect(!result.timedOut)
}

@Test func `input a suite never takes doesn't hold up the run`() throws {
    let big = String(repeating: "x", count: 1 << 20)
    let result = try run("""
        printf 'SUITE WAITING FOR INPUT\\r\\n'
        printf 'DONE\\r\\n'
        """, input: big)
    #expect(result.output.contains("DONE"))
    #expect(!result.timedOut)
}
