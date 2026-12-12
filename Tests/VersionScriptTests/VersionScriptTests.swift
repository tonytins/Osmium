import Foundation
import Testing

/// Runs tools/version.sh against throwaway Git repositories. Git is
/// isolated from the user's configuration, so settings such as commit
/// signing can't change the result.
struct Repository {
    let url: URL

    static let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("tools/version.sh")

    init(git: Bool = true) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("osmium-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if git {
            try run("git", "init", "--quiet", "--initial-branch=main")
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    func write(_ name: String, _ contents: String) throws {
        try contents.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    /// Commits whatever has changed, or an empty commit.
    func commit(_ message: String = "change") throws {
        try run("git", "add", "--all")
        try run("git", "commit", "--quiet", "--allow-empty", "--message", message)
    }

    @discardableResult
    func run(_ arguments: String..., environment: [String: String] = [:]) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.currentDirectoryURL = url
        var merged = ProcessInfo.processInfo.environment
        for name in merged.keys where name.hasPrefix("GITVERSION_") || name.hasPrefix("GITHUB_") {
            merged[name] = nil
        }
        merged["GIT_CONFIG_GLOBAL"] = "/dev/null"
        merged["GIT_CONFIG_NOSYSTEM"] = "1"
        merged["GIT_AUTHOR_NAME"] = "Test"
        merged["GIT_AUTHOR_EMAIL"] = "test@example.com"
        merged["GIT_COMMITTER_NAME"] = "Test"
        merged["GIT_COMMITTER_EMAIL"] = "test@example.com"
        merged.merge(environment) { $1 }
        process.environment = merged

        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let result = Result(
            status: process.terminationStatus,
            output: String(decoding: outputData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
            errors: String(decoding: errorData, as: UTF8.self),
        )
        if arguments.first == "git", result.status != 0 {
            throw GitFailed(arguments: arguments, errors: result.errors)
        }
        return result
    }

    func version(environment: [String: String] = [:]) throws -> Result {
        try run("sh", Repository.script.path, environment: environment)
    }

    func head(_ length: Int = 12) throws -> String {
        String(try run("git", "rev-parse", "HEAD").output.prefix(length))
    }

    struct Result {
        let status: Int32
        let output: String
        let errors: String
    }

    struct GitFailed: Error {
        let arguments: [String]
        let errors: String
    }
}

/// Makes a repository, runs `body`, and removes the repository either way.
func withRepository(git: Bool = true, _ body: (Repository) throws -> Void) throws {
    let repository = try Repository(git: git)
    defer { repository.remove() }
    try body(repository)
}

@Test func `the commit that sets the base version reports it as is`() throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", "0.2.100\n")
        try repository.commit()
        let result = try repository.version()
        #expect(result.status == 0)
        #expect(result.output == "0.2.100+main.\(try repository.head())")
    }
}

@Test func `each commit after the version file raises the patch`() throws {
    try withRepository { repository in
        try repository.commit("before the file, not counted")
        try repository.write("GitVersion.txt", "0.2.100\n")
        try repository.commit()
        try repository.commit()
        try repository.commit()
        #expect(try repository.version().output.hasPrefix("0.2.102+"))
    }
}

@Test func `changing the version file starts the count again`() throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", "0.2.100\n")
        try repository.commit()
        try repository.commit()
        try repository.write("GitVersion.txt", "0.2.200\n")
        try repository.commit()
        try repository.commit()
        #expect(try repository.version().output.hasPrefix("0.2.201+"))
    }
}

@Test func `only first-parent commits count`() throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", "1.0.0\n")
        try repository.commit()
        try repository.run("git", "switch", "--quiet", "--create", "side")
        try repository.commit("side 1")
        try repository.commit("side 2")
        try repository.run("git", "switch", "--quiet", "main")
        try repository.run("git", "merge", "--quiet", "--no-ff", "--message", "merge", "side")
        // The merge counts; the two commits only on the side branch don't.
        #expect(try repository.version().output.hasPrefix("1.0.1+main."))
    }
}

@Test(arguments: [
    ("v1.2.3", "1.2.3"),
    ("1.2", "1.2.0"),
    ("1.2.3-preview.1", "1.2.3-preview.1"),
    ("  1.2.3  \r\n", "1.2.3"),
])
func `accepted versions`(file: String, expected: String) throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", file)
        try repository.commit()
        #expect(try repository.version().output.hasPrefix(expected + "+"))
    }
}

@Test func `a label stays after the counted patch`() throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", "1.2.3-preview.1\n")
        try repository.commit()
        try repository.commit()
        #expect(try repository.version().output.hasPrefix("1.2.4-preview.1+"))
    }
}

@Test(arguments: ["preview-1.2.3", "1", "1.2.3.4", "one.two", ""])
func `malformed versions fail`(file: String) throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", file)
        try repository.commit()
        let result = try repository.version()
        #expect(result.status == 1)
        #expect(result.output.isEmpty)
        #expect(result.errors.contains("isn't a version"))
    }
}

@Test func `a missing version file fails`() throws {
    try withRepository { repository in
        try repository.commit()
        let result = try repository.version()
        #expect(result.status == 1)
        #expect(result.errors.contains("no GitVersion.txt"))
    }
}

@Test func `branch names become metadata`() throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", "0.2.100\n")
        try repository.commit()
        try repository.run("git", "switch", "--quiet", "--create", "feature/device_tree")
        #expect(try repository.version().output == "0.2.100+feature.device.tree.\(try repository.head())")
    }
}

@Test func `a detached commit uses the branch GitHub Actions names`() throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", "0.2.100\n")
        try repository.commit()
        try repository.run("git", "switch", "--quiet", "--detach")
        let head = try repository.head()
        #expect(try repository.version().output == "0.2.100+\(head)")
        let push = try repository.version(environment: [
            "GITHUB_ACTIONS": "true", "GITHUB_REF_TYPE": "branch", "GITHUB_REF_NAME": "main",
        ])
        #expect(push.output == "0.2.100+main.\(head)")
        let pullRequest = try repository.version(environment: [
            "GITHUB_ACTIONS": "true", "GITHUB_HEAD_REF": "fix/boot", "GITHUB_REF_NAME": "3/merge",
        ])
        #expect(pullRequest.output == "0.2.100+fix.boot.\(head)")
    }
}

@Test func `GitVersion.env sets the commit length, and the environment wins`() throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", "0.2.100\n")
        try repository.write("GitVersion.env", "# A comment\n\nGITVERSION_ABBREV=8\nGITVERSION_IGNORE_TAG_VERSION=true\n")
        try repository.commit()
        #expect(try repository.version().output == "0.2.100+main.\(try repository.head(8))")
        let overridden = try repository.version(environment: ["GITVERSION_ABBREV": "40"])
        #expect(overridden.output == "0.2.100+main.\(try repository.head(40))")
    }
}

@Test(arguments: [
    ("GITVERSION_COLOR=blue\n", "unknown name"),
    ("GITVERSION_ABBREV=8\nGITVERSION_ABBREV=9\n", "twice"),
    ("GITVERSION_ABBREV\n", "has no '='"),
    ("GITVERSION_VERSION=1.0.0\n", "can't set GITVERSION_VERSION"),
    ("GITVERSION_ABBREV=3\n", "from 4 to 40"),
    ("GITVERSION_IGNORE_TAG_VERSION=maybe\n", "must be 1, true"),
])
func `bad settings fail`(file: String, message: String) throws {
    try withRepository { repository in
        try repository.write("GitVersion.txt", "0.2.100\n")
        try repository.write("GitVersion.env", file)
        try repository.commit()
        let result = try repository.version()
        #expect(result.status == 1)
        #expect(result.errors.contains(message))
    }
}

@Test func `outside a checkout the base version is printed with a warning`() throws {
    try withRepository(git: false) { repository in
        try repository.write("GitVersion.txt", "0.2.100\n")
        let result = try repository.version()
        #expect(result.status == 0)
        #expect(result.output == "0.2.100")
        #expect(result.errors.contains("not a Git checkout"))
    }
}

@Test func `a version file that isn't committed yet counts nothing`() throws {
    try withRepository { repository in
        try repository.commit()
        try repository.write("GitVersion.txt", "0.2.100\n")
        #expect(try repository.version().output.hasPrefix("0.2.100+"))
    }
}
