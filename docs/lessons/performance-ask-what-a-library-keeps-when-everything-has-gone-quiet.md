# Performance: Ask what a library keeps when everything has gone quiet

**Date**: 2026-12-26
**Lesson**: curl keeps four connections for each transfer that is running, unless it is told a number. That suits a tool that ends; a page goes quiet and comes back, and found its connections closed.

**Why**: A cache whose size follows the work of the moment is emptied by the last piece of work, just before it would be of use. No single load shows it: during the load nothing is missing.

**What Happened**: GitHub #1681. A rehearsal of the network beside Chrome, Firefox and Safari had 12 rows that took over twice the slowest of the three, all of them "six at once over HTTP/1.1, again and again" over a path with a round trip: 305 ms where the three took 105 to 110. The server's own count of each connection's requests showed it at once: in every round one connection was new and the oldest was gone. As a transfer ends, `Curl_cpool_conn_now_idle` (lib/conncache.c) closes the oldest idle connection when there are more than four for each transfer that still runs, so the end of a burst leaves four. A recorded real page that was opened a second time made 52 new connections where Chrome and Firefox made 4. It was so in the first release. No test saw it, since every benchmark page used one server and one connection, or was loaded once.

The other end of the same question came with the repair. A tab at rest closed its last connection after two minutes, as it was meant to, and the process was as large as before: 13.4 MB of its own after 101 connections, and 8.4 after the page's next timer. The event loop asks for the allocator's free memory once, as it falls idle, which is two minutes before the connections go, and a parked tab's loop never works again. "No connection is left" had looked like the whole answer until the memory was read at the same moment.

**Fix**: `CURLMOPT_MAXCONNECTS` for the network thread's multi handle, `CURLOPT_MAXCONNECTS` for a transfer that curl drives by itself (its number is five otherwise), and a limit of our own in number and time (`NetworkContext.keeping`, `tidy`). When the last one has gone, the network thread asks once for the allocator's free memory, through the process's gate (`giveBack`).

**Takeaway**: **For each thing that a library keeps, find out how much is left of it when nothing runs, and measure the second time, not only the first: the second burst, the second load, the second tab.** And put the count beside the time: a number of new connections says in one run what a time says in twenty. When something is let go, read the process's memory after it has gone, not only that it went.
