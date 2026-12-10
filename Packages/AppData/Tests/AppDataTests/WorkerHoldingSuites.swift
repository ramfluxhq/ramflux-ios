// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Testing

/// The suites whose test SDK holds a bridge worker thread until the test lets it go (a call parked
/// on a gate, an upload that runs inside its call, a paused start). They run one test at a time.
///
/// `RamfluxClient` runs every SDK call on an `OperationQueue`, whose threads come from the
/// constrained GCD pool. The kernel caps that pool per process in proportion to the CPU count
/// (`kern.wq_max_constrained_threads` is 90 on an 18-core Mac; a three-core hosted runner gets a
/// sixth of that). Run in parallel, these suites held enough of those threads that the calls of every
/// other test, and the very calls the holders waited for, could not start, so tests across the
/// package ran into their waits and time limits. One holder at a time stays far below the cap.
@Suite(.serialized) enum WorkerHoldingSuites {}

/// Waits until `condition` holds, for steps that end in work the test does not await. Between
/// checks the task sleeps rather than yields, so a waiting test never keeps a thread or a CPU busy
/// while the work it waits for needs them. There is no deadline of its own: a condition that never
/// holds ends when the test's time limit cancels the test, and the caller's `#require` then fails.
func waitUntil(_ condition: () async -> Bool) async {
    while !(await condition()), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
}
