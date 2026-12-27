# Architecture: A name on the disk that a table decides moves when the table is made anew

**Date**: 2026-12-26
**Lesson**: Before a table that is compiled in is made anew, look for every name that was made with the old one and outlives the process.

**Why**: The list of public suffixes says which hosts are one site. Crane's profile directory named a page's storage by its origin and its site, so the list was a part of each name on the disk. Nobody saw that for thirteen months, because the list had never changed since the names came (GitHub #1627, #1628).

**What Happened**: The list was to be made anew: 797 rules more and 129 fewer, a change of one generated file. Its reader's tests would have passed. But a page of a host whose rule came would have looked for its localStorage, its databases and its caches under another name, found nothing, and whoever was logged in there would have been logged out. Chrome, Firefox and Safari name such storage by the origin alone. The list, the cookies that were set for a whole domain, and the three stores that look for an older name went in together.

**Fix**: List who asks the table, and of each answer ask whether it is kept: in a file, in a store's keys, in a cache, on another machine. Then write what an older version wrote with the old table, read it with the new one, and read it with the old one again, as after a rollback.

**Takeaway**: **A table that decides a name on the disk is a part of the file format.** Change it as you would change the format: with the older names still found, and the version before still able to read.
