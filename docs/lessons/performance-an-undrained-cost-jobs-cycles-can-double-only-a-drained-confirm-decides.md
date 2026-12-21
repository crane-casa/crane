# Performance: An undrained cost job's cycles can double - only a drained confirm decides

**Date**: 2026-12-20
**Lesson**: A Linux cost job runs beside the host's builds, so its cycle and wall-time figures can swing by a factor of two on a row whose instruction count does not move. Read a speed-tripwire trip from a job as a question. A drained confirm window answers it: `--verdict=confirm`, the same page, and the lane's tip measured against main's console directly.

**Why**: An instruction verdict (`perf_bench window --verdict=instructions`) is queued as a job. It judges a count, which other processes on the host do not change, so it needs no drained host. The #692 speed tripwire reads the same launches' cycles and wall time. Those depend on everything else the host runs: a build, another lane's window, a load spike within one launch. A trip there names a page to re-time, not a slowdown.

**What Happened**: Lane parse1 ([rulings parse1-19..21]) ran a Linux D,C job over workloads/attributes.html at its merged tip against the pin. Instructions were within the bar. The tripwire tripped on dom.first-child (cycles 2.186, wall 2.216 at instructions 0.690, launches 11.75-12.88 ms against 5.38-5.75 ms) and on dom.set-get-attribute (cycles 1.165).
- The lane ran three consecutive drained confirm windows on the same host: tip against the pin, main's console against the pin, and tip against main.
- dom.first-child read 0.725 cycles against the pin on both consoles: the doubling never came back.
- set-get-attribute stood at 1.10 against the pin on main already, and tip against main was within the quiet bars (cycles 1.073 at instructions 1.000). Main ruled it placement.
- A shared `--group` window would have put both consoles in one window, but it refuses Linux even under --verdict=confirm (a #692 follow-up). Consecutive single windows on one drained host stand in for it.

**Fix**:
1. On a tripwire trip in a job, queue a drained confirm over the tripped page with `crane-pool.sh queue <host> <mirror> cost '<perf_bench window ... --verdict=confirm --only=<page>>'` and wait with `queue-wait`.
2. Measure the lane's tip against main's console at its merge base in that window as well as against the pin. That pair decides whether the rise is the lane's; tip against the pin and main against the pin show where it was already.
3. Only if the tip-against-main pair trips, look with cycles and branch stacks (`perf record -e cycles -j any,u`) on that row in both consoles.

**Takeaway**: **A cycles trip from an undrained job is a question, not a finding: a drained confirm of tip against main answers it.**
