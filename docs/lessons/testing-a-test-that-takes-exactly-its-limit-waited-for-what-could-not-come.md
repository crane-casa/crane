# Testing: A test that takes exactly its limit waited for what could not come

**Date**: 2026-12-28
**Lesson**: Twelve green tests took 20, 40 or 60 seconds each, as long as the limits of a wait to the tenth of a second. None had a slow machine or a slow page: each waited for an event that its own setup had made impossible, and passed when the limit let go.

**Why**: A wait with a limit that only ends the loop (`while (waiting.on(...))`) cannot tell "it came" from "it never came". The test goes on, asks its question, and is right by chance. So a round number of seconds is the only sign that the premise was never met.

**What Happened**: `refcount_pending_activity_owners_test` waited for `globalThis.closed`, set by a socket's close event. `closed` is the window's own and read-only, so the assignment did nothing: the test waited a minute, and never knew whether the socket had closed. `ka2_deferred_fetch_test` asked that no second request comes by waiting for one, a minute too. Ten tests took a host's six connections with six fetches of one address; the HTTP cache has five of them wait for the first one's answer, at most 20 seconds (`src/fetch/cache/http_cache.zig` `in_flight_wait_ms`), so the connections were taken only then.

**Fix**:
1. List the tests whose time is within a second of a limit: 10, 20, 30, 60 seconds or twice that (the launcher writes each test's `duration_ms`).
2. Where the limit is reached, the test fails and says what did not come: `if (!waiting.on("the socket closed")) return error.SocketNeverClosed;`.
3. That something does not come is asked at an event behind which it cannot come any more: no fetch is under way after the page's end.
4. Fetches that are there to hold connections have an address each, or `cache: 'no-store'`. A page's own names are none of the window's (`closed`, `document`, `location`).

The twelve took 384 seconds together on a busy host, and take 1.6 on a quiet one.

**Takeaway**: **Sort the tests by their time and look for round seconds. A test that takes exactly its limit has not been slow: it has waited for something that cannot happen, and its verdict is not about what its name says.**
