@testable import Brega

// The in-memory iCloud zone exists in debug builds only; Release test runs
// (the on-device timings, N-07) leave these tests out.
#if DEBUG

/// The app's in-memory iCloud zone, with test controls.
typealias FakeSyncDatabase = InMemorySyncDatabase

#endif
