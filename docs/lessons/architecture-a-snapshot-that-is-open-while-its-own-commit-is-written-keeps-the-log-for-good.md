# Architecture: A snapshot that is open while its own commit is written keeps the log for good

**Date**: 2026-12-27
**Lesson**: A store that writes into a log first (SQLite's WAL mode) copies the log only up to its oldest reader, and begins it again only when nobody reads from it. Whoever holds a read transaction decides how large the log becomes, and the writer hears nothing of it.

**Why**: The rule is met by itself where transactions are short, so nobody thinks of it: the log stays at 4 MB in every test. It is broken by design where a transaction keeps its view of the store until its own commit is written. At each commit there is one reader then, the committer itself, and the log has everything that was ever written.

**What Happened**: IndexedDB took a snapshot at the first read of a transaction and gave it back when the transaction was over, after its commit (GitHub #1902). A page that wrote 4 MB and deleted them again, sixty times, had 260 MB on the disk; Chrome has 7. The file stayed so when the page went, when the browser ended and at the next start. It was in the first release, and no test, sweep or benchmark said so, for none of them looks at the size of a file. A forgotten browser of a test run found it, with 12 GB after two hours.

**Fix**: (src/storage/indexeddb/backing_store.zig, src/platform/kit/sqlite/root.zig)
1. The snapshot ends as the commit begins: nothing is read after it.
2. Transactions of other object stores may overlap without an end, so one of them always reads. When a commit finds a large log that it cannot empty, it says so (`log_waits`), and each transaction gives its snapshot back after every read until the log is empty. It may do that, for the scheduler keeps writers away from the stores of a running transaction: the next snapshot shows it the same.
3. A commit that finds the log over 8 MB copies it whole and cuts the file, and the browser looks at its start and at its end.

**Takeaway**: **For each long-lived reader, ask what it keeps the writer from giving back, and let it go before its own commit. And measure the files that a session leaves, not only its memory: the size of the profile after a page has written and deleted belongs in a test.**
