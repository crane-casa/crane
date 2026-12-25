# Architecture: A list that the specification walks is kept by what it is asked for

**Date**: 2026-12-25
**Lesson**: A specification says what an operation answers by a walk over a list. A store that does the walk as it is written reads all that it holds for each question. Keep the entries under what they are asked for, keep what is large apart from what is compared, and hold the answers against the walk in a random test.

**Why**: "For each requestResponse of cache's list" is right and says nothing of where the list is. In Crane it was in SQLite, and a record held the request, the response and the response's body in one value. So one `cache.match()` read and copied every body of the cache, and `cache.put()` did the same before it wrote. The cost of a call grew with the bytes that the cache held, and the cost of filling it with their square.

**What Happened**: nytimes.com's service worker puts 704 files in a cache as it installs. Crane took 15 seconds of processor time for that, Chrome 160 under four, and 92% of Crane's was on the storage thread. With 800 responses of 20 KB held, a match took 11.6 ms against 0.2 (GitHub #1279). No suite had a row for it: each test of the Cache API holds two or three responses.

**Fix**: An index in the store by the hash of the request's URL and of its query, so that ignoreSearch asks with the first alone; bodies under a key of their own, read for a response that is handed out (src/service_worker/cache/store.zig, `Candidates`, `Bodies`). The specification's test of an entry stays as it was and decides. A cache that an earlier version filled gets its index at its first use, and answers by the old walk where the store takes no writes.

**Takeaway**: **For every operation on something that grows, a test counts what it reads with 100 and with 400 held, and expects the same number. And the older version's file goes into the repository before the new layout does: today's program is the last that can write it.**
