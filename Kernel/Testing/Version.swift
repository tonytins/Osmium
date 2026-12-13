/// Test kernels' version. The real kernel's is generated from Git by the
/// Makefile; test kernels leave it out, so a new commit doesn't rebuild
/// every suite, and use this instead.
enum Version {
    static let text: StaticString = "test"
}
