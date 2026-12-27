# Testing: A thing that every runner uses has one speed, however many runners ask

**Date**: 2026-12-26
**Lesson**: A test that times out in a whole run and passes alone may have lost nothing: it may have waited its turn at something that all runners share. Ask the journals of many runs what ran beside it before you look for a lost step in the browser, and take a part of the shared thing away before you name it as the cause.

**Why**: Runners multiply what they ask for, and not what answers them. WPT's dispatcher hands messages from page to page through the test server, which is one Python process for each port: it gives 250 to 1,400 answers a second, on a host with 32 threads as on one with eight. Up to that nobody waits. Past it everybody does, and a chain of requests, each of which needs the one before it, is late by all of their waits together.

**What Happened**: GitHub #1580. `duplicate-name-order.html` timed out in a few whole runs and never alone. The report argued that a run that only is slow does not take ten times as long, so that a step had to be lost. It does take ten times as long: the test sends 60 requests one after the other, and each took 255 ms instead of 3.

1. The journals had it. In 82 kept runs the files that the other runners took while this one ran could be read off the queue. With none that uses the dispatcher the test took 1.4 s; in the two runs that failed there were 26 and 54. 224 files of the list use it, up to 32 in a row.
2. The requests' own times ruled the browser out. Resource Timing says how long a request waited before it went out and how long at the server. In the rounds that failed: 53 ms and 255 ms, and none without an answer had been asked more than 366 ms before.
3. Another browser in the same place ruled it out once more. Chrome 160 asked as often as Crane, 21 times a second for a page, and its requests waited as long. Firefox 162 and WebKit 27.2 ask as often too; their waiting was not measured.
4. **I named the wrong part of the server.** Each answer holds the one lock of the server's store and asks the store's process six times, so I wrote that this lock was the cause. A copy of the script that answers without the lock gave 662 answers a second for 626. A profile had the two real costs: the server compiles the script again for every request, and sends an answer of 9 bytes in 35 pieces, each of which gives up Python's global lock. Without those two it gave 3,086 for 1,390.
5. The first trial of those two changed nothing at all, to the last digit of noise. The changed files were not loaded: Python looks for modules beside the file that a script's link points to, not beside the link.

**Fix**: `tests/wpt_runner/server_share.zig`. Before a file that uses the dispatcher a runner takes one of twelve places on the host, a lock file that all runs share as they share the server, and gives it back afterwards. The test's own clock starts when it has one, so that a wait never decides a result, and a run's journal says how many places there were. The two costs are WPT's to repair, and are proposed there.

**Takeaway**: **Count what the failing run had beside it. Then prove the part you blame by taking it away, and have the changed copy say that it is the one that runs.** A limit on a shared thing belongs to the host and not to a run: an A/B has two runs on one server.
