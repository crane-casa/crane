# Architecture: A restriction that several clients may set is held for each of them

**Date**: 2026-12-26
**Lesson**: Where more than one client can set a rule on the same object, keep each one's, and let all of them hold; "the last one's, with its owner's name on it" is for a value, not for a rule.

**Why**: A record with one value and one owner has two holes that look like bookkeeping. A second client that sets nothing writes its nothing over the first one's rule, and when the second one goes, what it had replaced does not come back. For an emulated screen that is a choice. For what keeps a browser away from an address it is a hole.

**What Happened**: A page's and a worker's record (src/html/window/host_overrides.zig) kept one list of URL rules for all DevTools sessions. The MCP server's `--blockedUrlPattern` is one session for each page of a site on the site's service worker, and `Network.enable` of a new one took the rules away until its own came, one command later. One in fifteen runs of a test let a request through (GitHub #1780). The race was looked for in how the worker is started, and the cause was in who else may write; the same record had a second fault that needed no race at all, a session that went.

**Fix**: Each rule and header carries its owner in one list. Setting replaces the owner's own, going takes the owner's own, and the reader asks the first match of each owner: refused where one refuses. Tests with two sessions, where one only enables, sets something else, clears, or goes, show each hole without a race.

**Takeaway**: **When a test of a rule fails once in a while, ask first who else writes the record that the rule is in, and what is left of it when that one goes.** A test with two clients is steadier than the race, and finds more.
