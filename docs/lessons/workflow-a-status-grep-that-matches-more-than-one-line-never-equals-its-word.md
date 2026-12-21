# Workflow: A status grep that matches more than one line never equals its word

**Date**: 2026-12-20
**Lesson**: A waiter that reads a state out of a report by matching a key, such as `awk '$1=="linux-2"{print $2}'`, gets every line the key matches. When the report names the key twice, the "state" holds two words and never equals the one the waiter compares with. The waiter then waits its whole limit, silently.

**Why**: Reports written for people repeat names. `crane-pool.sh status` lists linux-2 once in its host table (`linux-2  open ...`) and again in the window-queue section (`  linux-2  idle (no queued window running) ...`). awk splits the leading spaces off, so `$1` is `linux-2` on both lines. The command substitution joins both second fields: `open` and `idle` on two lines.

**What Happened**: Lane parse1's round-3 Linux verify, A/B and cost steps were refused while w8-l's home host was closed for another lane's A/B window. The lane armed its own waiter: poll `status` every 3 minutes until linux-2 reads `open`, then run the chain. linux-2 opened within the hour, but the waiter's state read `open` and `idle` together and never matched. It polled for its full 6 hours, and the gates started 6 hours late.

**Fix**:
1. Do not write a waiter for a host window: queue the window with `crane-pool.sh queue <host> <mirror> <kind> ...` and wait with `crane-pool.sh queue-wait`. The host keepers hand the host on, as the pool intends.
2. If you must read a report, take exactly one line (`awk '$1==h {print $2; exit}'`), or better, a machine-readable source the tool provides.
3. Print what the waiter read on every poll, not just at the end, so a stuck comparison shows in minutes.
4. On a timeout, a waiter must fail loudly with what it last read. Here it printed `open`/`idle` only after 6 hours.

**Takeaway**: **A key grep over a human-readable report can match more than one line: take one line, print every read, and prefer the pool's own queue over a hand-written waiter.**
