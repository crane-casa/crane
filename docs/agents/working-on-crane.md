# Working on Crane: the details behind AGENTS.md

Moved verbatim from AGENTS.md (2026-11-03). The core keeps each rule as one line and points here.

## What Crane is: the details

A web platform engine in Zig. ~1M lines, 6,300+ files. V8 for JavaScript via a
hand-written C++ FFI wrapper (`src/runtime/engines/v8/v8_wrapper.cpp`, ~9.8k
lines).

Subsystems in `src/`: browser, dom, html, css, selector, fetch, streams, xhr,
websocket, service_worker, storage, cookiestore, csp, trusted_types,
permissions, webdriver, intl (CLDR), url, encoding, mimesniff, infra, webidl,
file, fs, quirks, referrer_policy, urlpattern, console, hr_time, platform,
js_bindings.

The WebIDL surface is **generated** from 341 official IDL files into 1,263
interfaces, with 1,270 hand-written impls behind them.

Layout is a pluggable backend (`src/platform/layout_backend.zig`) — Crane is the
web platform, the host supplies pixels. It links for `aarch64-ios`.

Conformance is judged by WPT (`zig build wpt`), not by our own tests.

So **"framework X does not use this" is not a reason to leave something out**,
and neither is it a reason to stop halfway through an algorithm. That criterion
was used by mistake early in this work and produced two real defects: an
`addEventListener` options flatten that handled only the boolean form because
"React passes booleans", which made `addEventListener(t, fn, 2.3)` register as
a bubble listener when the spec says capture; and `navigation-api/` excluded
from the WPT worklist on the grounds that React and Phoenix do not need it.
When in doubt, implement what the spec says and let WPT report the gap - and
where the spec text and the browsers disagree, golden rule 2 decides: the
browsers win, unless they are only behind a newer spec.

**Stuck on HOW to implement something? See how an engine that already has did it.**
The specs say what; every problem this engine meets - wrapper lifetime, handle
ownership, teardown order, event dispatch, parser state - was met and solved in
V8, WebKit, Blink and Gecko first. Find out how BEFORE designing a mechanism, not
after a theory has failed: from a file where its own licence allows it (below),
else from their documents, talks, bug trackers and probes:

**Compare all three, then choose for Crane** (the user, 2026-12-16 12:30 AM ET: "why not cite all of the browsers on what would be best for Crane?"). For an engine-internal design - anything a page cannot observe: threading, ownership, teardown, caching, process or renderer lifetime, data structures - find out how Blink, Gecko and WebKit each solve it (their design documents, talks, bug trackers and probes; a source file only where its own header's licence is one that MIT can carry: the-rules.md, "Other engines' code"), compare them, and choose (or combine) what fits Crane's own architecture: one process with a thread per Browser, not a process per renderer; a reference-counted DOM; a renderer behind the platform layout protocol; Zig with an engine adapter. The commit or design note cites all three and says why the choice fits Crane. "Chrome does it this way" alone is never the reason. Web-observable behaviour is decided by golden rule 2: the best solution on its merits, with what each of the three does beside it. Only what Chrome defines (CDP, chrome-devtools-mcp parity) follows Chrome.

**A measure asks all three as well** (the user, 2026-12-26 4:37 AM ET: "Crane is NOT a Chrome-like browser. I have repeatedly told you to do fair comparisons and contrasts between ALL the ... major browsers"). A tool that measures against Chrome alone bends Crane towards it: docs/lessons/workflow-a-measure-against-one-browser-bends-the-engine-towards-it.md. A comparison of real sites, of boxes, of times and of memory has a column for Chrome, Firefox and Safari (its WebKit, or the Mac's Safari), each on the same page, and says "not asked" where one is missing.

**Read the research too** (the user, 2026-12-17 11:31 PM ET: "also consider any academic research. There may be solutions that vendors haven't implemented in academic research that would be best for us"). Before choosing a design, search the academic literature for the problem as well: papers and theses in the venues where browser, language-runtime and systems work is published (PLDI, OOPSLA, ISMM, ASPLOS, OSDI/SOSP, USENIX ATC and Security, WWW, IEEE S&P, CCS, NDSS; arXiv; the engines' own published papers). Weigh a published approach on the same terms as the three engines' designs: correctness, what real pages and agents need, security, performance, simplicity, and how it fits Crane's architecture. A design no browser ships can be the best one for Crane (golden rule 2 already allows departing from every browser); where a lane takes one, the design note cites the paper (authors, title, venue, year) beside the three engines and says why it fits Crane better, and a spec-observable departure gets its docs/deviations.md line as usual. Say so too when the search found nothing that beats the engines.


| Question | Where |
|----------|-------|
| V8's contract for an API (handles, weak callbacks, embedder roots, CHECKs) | `jsengines/v8/include/*.h` - V8 13.1 (the linked prebuilt), local; the doc comments ARE the contract. Source: `jsengines/v8/v8/` is a full checkout at a NEWER V8 (14.6 on 2026-10-19): read the linked version with `git -C jsengines/v8/v8 show 13.1.99:<path>` |
| How a browser binds the DOM to V8 | Blink: `third_party/blink/renderer/bindings/` and `platform/bindings/` (script_wrappable, dom_data_store, the GC controller) in https://github.com/chromium/chromium, each file by its own header |
| A readable implementation of the DOM's bindings | WebKit: `Source/WebCore/bindings/js/` in https://github.com/WebKit/WebKit, those files whose own header is a BSD licence (many of `Source/WebCore/dom/` are under the LGPL) |

**Which of them may be opened** (the user, 2026-11-15 and 2026-12-29; the rule with its reasons:
[the-rules.md](the-rules.md), "Other engines' code"). The licence in the exact FILE's own header decides, not its project's name:

- **LGPL, MPL, GPL, AGPL, or no licence: never opened** by anybody who writes Crane. That is all of Gecko and of Servo's
  Stylo, much of WebKit, and what of Blink came from it. A file with a second head under one of them ("portions of this code
  based on ...") is such a file. What the browser does is asked of it from outside: a probe of the three browsers,
  web-platform-tests, their documentation, their bug trackers.
- **BSD, MIT, Apache-2.0 or a licence of that kind:** the file may be read, followed and, where that is the best way, copied.
  A comment at the place names the project, the file, the commit and the licence, with "THIRD_PARTY_NOTICES.md" in it, and
  the entry there comes in the same change (`zig build lint-notices` holds the two to each other). Nobody writes "reproduced,
  not copied": what was followed is named.
- **When it is not clear which it is,** it is not opened: ask "main".

A function that is taken over carries assumptions about reference counting, tracing and threads that this engine does not
share: most often the design is worth more than the code.

For BEHAVIOUR, check all three browsers (Chrome, Firefox, Safari: wpt.fyi, a probe), not Chrome alone - golden rule 2 decides between them.

## Engine work

**Engine work** (V8 handle ownership, allocator lifetimes, teardown order, the
FFI boundary, build/codegen): there is no spec. Read the code, and prefer a
measurement over an assumption — `gc_bench`, `leaks --atExit`, the live-handle
counters. Guessing at ownership here has shipped use-after-frees twice.

**A change's cost is a pair, read by one command** (docs/performance.md, "A lane's
cost pair"): the tip against its base, both consoles built in the lane's own
mirror, in a timed window on macos-1.local - a default pass for time and
instructions, and a memory-only pass with `MallocLargeCache=0 MallocMaxMagazines=1` on both sides and
ALWAYS `--collected` (so that a memory row over the bar can be cleared by its
collected figure as well as by its levels), then `perf_bench cost --default=<D>
--memory=<M>`. Its verdict is AGENTS.md's 3% rule, and its table, with every
launch of every row above the bar, goes into the merge report.

**A change of what the engine does with the language runs ECMA-262's own
tests** (GitHub #1355): another V8, a flag that it starts with
(`RUNTIME_V8_FLAGS`), or a hook that the adapter or the DOM gives it - modules,
`import()`, realms, `document.all`, the queue of promise jobs. `zig build test262
-Dtest262 -j2` runs all of them in the release crane, half a minute once that is
built, beside the list of the runs that are known not to pass
(tools/test262/known.txt). A run that is new on it needs its reason in the
commit; one that passes now comes off it in the same commit (`-- --update`).

## Doing a task: batching the gates

### Batch the expensive gates (the user, 2026-11-01)

Wall-clock time matters as much as tokens. A full `zig build test` is 30-45 minutes on a shared host, a
ReleaseSafe runner build about 12, and a sweep over an hour. Never pay those for a two-line change on its own.

- **Each change still gets its own cheap proof:** its targeted test fails first, then passes
  (`-Dtest-file=`, `--repeat`, a few WPT files).
- **Changes whose files and WPT directories don't overlap share ONE native gate, ONE runner build and ONE
  A/B** over the union of their directories. The directories keep the attribution, and each change is
  still its own commit.
- **Before starting any gate or run over 20 minutes,** look at what else is about to land, and batch it in
  instead of starting the next long job the moment this one ends.
- **WPT pass counts and timing come only from the production runner** (`wpt_runner`, the release
  console's build: the user, 2026-11-09). A batch that touches memory, lifetime, teardown, the engine
  adapter or the event loop also runs the bug-finding runner (`wpt_runner_bug_finding`) over the same files
  and reports its gate and its differences, never its pass counts (.claude/rules/wpt-workflow.md, "The two
  runs").
- **A cost pair runs on the cost base of the day** (the user, 2026-12-10). Run `tmp/remote/costbase.sh check`;
  on USE, merge the pinned base (not a newer main) at the start of the gate round, and queue the pair `--share`
  against the store's console, so up to four lanes share one window (docs/performance.md "The cost base of the
  day").
- **A pair too long for one window may run as several** over disjoint workloads, of one tip and one base
  (lane mgpair1, GitHub #582): merge_gate judges each window's verdict and needs their rows together to
  cover the diff's. Keep only one window per workload in evidence/ (move a superseded one to superseded/).
  A Mac memory window from an earlier tip still pairs with a later Linux window when every file of yours
  changed since stands by main's `evidence-stands` ruling for the memory window's tree: ask for the ruling
  instead of re-running the Mac window.
- **An `evidence-stands` ruling names the kinds of evidence it covers** (lane mgtool3, GitHub #602; required
  since lane mg733, GitHub #732): the last column, `ab`, `native`, `smoke`, `cost-instructions`, `cost-memory`,
  comma-separated. `native` and `cost-instructions` may name one OS: `native:linux`, `cost-instructions:macos`.
  A refactor on a per-call path leaves the A/B and the memory window standing, not the instruction pair; main
  names the kinds, and you write them into the line. merge_gate refuses a line without the column and prints
  what each ruling let stand.
- **A second A/B can stand in for files the first one lacks** (lane mg733): main's `ab-waived` ruling with the
  key `in:<the other A/B's tip>` says so. merge_gate judges the other A/B as it judges the first: every file its
  list adds, every loss. When both lists hold a file, the A/B whose tip descends from the other's decides.
- **Rows main added to the perf suite after your pair are not yours** (lane mgtool3, GitHub #619, [ruling
  mgtool3-1]): merge_gate holds a pair to the suite at its own tip. A new row is required only when a row-map
  line of your own diff names it (a WIDE line does not); then run a window over only the new rows at your
  merged tip - it joins the older pair - never the whole suite again.
- **A ruled flake clears in an `&&` chain** (lane mgtool3, GitHub #614): a job that stopped at a test step
  whose only failures are FLAKY / ORDER-DEPENDENT verdicts is read step by step; the flaky step counts by its
  `flaky` ruling, and each step the chain skipped is MISSING until it runs (one job of just those steps).
- **A merge of main that only adds worklist files does not void your A/B** (lane mgpair1, GitHub #600):
  merge_gate reads the sample at the A/B's own tip, and a file main added outside your mapped directories
  is not required. Re-run only for files added inside your areas.
- **Merge current main into your branch before you report.** If your gated tip's tree is the tree the
  integrator would merge, your gates stand and the merge needs no re-run.

### A quick build for your own answers (January 1, 2027, GitHub #2201)

Between two edits you want to know whether a change lost a web test, or what it costs. That takes no release: a quick build is a tenth of the work after a change (docs/building.md, "A quick build"). The pool's hosts keep main's objects and every lane's in one directory, so the first one in a new tree is quick too.

| You ask | With |
| :--- | :--- |
| the script tests of some folders | `bash ~/crane-quick-web.sh <main's base, ten digits> --dirs=dom/,html/dom/` on a host that has that base. What is lost is asked three times more on both sides, and then of main's own quick build |
| the reference tests of some folders | `bash ~/crane-quick-ref.sh css/css-flexbox/,compat/` on the host that has the suite's container. Beside the list of those that main passes; what is lost is asked three times more, and then with main's last crane-webdriver |
| the instructions of a row | two quick builds and `perf_bench count` (docs/performance.md, "Counting a change of your own"): it finds a move of more than 3 %, and clears no row |

Each is one pool job in your own mirror. None of them goes into a hand-in: the web tests and the cost pair of a hand-in have the program that ships on both sides, and the tools refuse a quick build there.

### How a change lands: `lander run` (the user, 2026-12-28, GitHub #2175)

A change waited ten hours for a landing after it was proven. A program lands now, all day, and a change that is handed in is on main about an hour later. Why each part is as it is: `tools/lander/land.zig`, `round.zig` and `behind.zig`, at their heads.

**A lane** hands in with `lander prove` (AGENTS.md, "A change") and is through. It does not merge main because something landed, waits for no slot and asks nobody. It proves one branch at a time in a checkout, and refuses a second one while the first runs. `lander wait <branch>`, as one background command, ends when the change is on main (0) or has gone back (1), and says why.

- A proof of which one job failed is not done again from the start: the same command at the same commit keeps what passed and asks for what failed alone. A test that has an issue already, and passed each time that it ran alone right behind its failure, ends no proof; the change's paper names it. One that fails alone too does.
- A change goes back alone: with what failed, the file that does not compile, or the change that it conflicts with. Repair it on the branch, commit, `lander prove` again. The others in its round go on without it.
- What it is built on lands first: the paper that `prove` writes names it, and the change waits for that by itself.
- A row that the change makes dearer than the bar of 3 %, and that the integrator has allowed, stands in a line of its own in the message: `Dearer-row: <row> <instructions|steady|peak> <the most, as 1.050>`. The pair behind the landing reads it there, says "announced", and searches for nobody. What is over the number in that line is a finding as any other.
- A change that is on main can still be taken out, by a revert that lands first in the next round. Its issue is open again then. To bring it back: merge main into the branch, `git revert` the commit that took it out (without that the merge brings nothing, for main has the change's commits), repair it, prove it.

**In front of main** (`tools/lander/checks.zon`, "front"): the whole test suite, the browser's tests, new and changed tests ten times, the links of both Linux programs, the tools' own tests when a tool changed, and the C libraries of the release library for each target when the build or a C file changed. They run on exactly the commit that main moves to. A round takes what is ready, ten changes at most; one is enough. A check stands here only while a round with it ends within 25 minutes in the middle and 35 in the worst tenth.

**Behind main** ("behind"): the web comparison with both runners, the releases and their smoke, ECMA-262's tests, everything on macOS and on arm64, ThreadSanitizer, extreme numbers for every call and command (`number-hunt`), and the pairs of instructions and memory. The web comparison has two lists: the worklist, which the results count, and `tests/wpt_guard.txt`, files that pass whole and are nobody's number (docs/wpt-update.md). The reference tests that pass have a list and a check of their own, `reference`. Each goes round without a pause, on main's newest commit against the last one that it passed. The program looks for the change that a finding belongs to, by asking the check again without it, and takes it out. It takes one out only for something with a name: a test, a file of the web tests that is lost again in two of three runs, a row, a file that does not compile. Any other end is `stuck`, and blames nobody. (The program can also take main back in one commit to the last tree that passed everything when nobody is found within an hour. `search_minutes` of its settings has that off until January 8, 2027; it is asked again then, with the list of all ends without a name.)

A nightly is made from the newest commit that has passed everything: the branch `proven` of the repository names it, and the program moves that. At 8 PM ET it chooses main's newest commit for the night, which every check takes next (docs/releasing.md, "Which commit a nightly is made from"). The integrator may name it earlier in the day (`night.json` of the program's state, with that day's date), and it stays.

- A change whose work is speed or memory is measured by itself. For the night's commit the pairs take everything in one step; the landings that they step over are measured by themselves behind the nightly, from 4:15 to 8 AM ET, the oldest first, and what is over its bar there is told (`hidden_loss`), not taken out. All others share a pair; up to ten landings of the week are measured alone on Sunday (`lander single`), and two hidden losses on two Sundays in a row bring back a pair for each change.
- A change of V8 handles, lifetimes or teardown still owes the regression protocol before it is handed in (tests/AGENTS.md).

**A test that fails once and then passes twenty times** is a CHANCE: the round goes on, and the test gets an issue the first time. The same test again within seven days, without a repair, holds the landing until its owner has said why (`lander explain '<test>' '<why>'`).

**What fails** is asked alone, three times with its seed, at the round's commit, at the commit of main below it, and at the commits around the change whose files say that it is his. It is a change's when it fails with that change and not before. A change that is found goes back at once; the others are joined again when everything is answered. A test that failed each time, in a check that has ended, is asked about while the other checks still run, and its change's going back does not wait for them. A test that fails for its seed at main's commit too, and whose file passes with another seed, is an old bug of main's: no change waits for it, and it gets an issue. The second one in a round stops the round, and so does one that crashes, leaks or fails with every seed.

**The integrator** starts it (`lander run --land --take-out`), reads `lander status`, and answers what only a person can:

| It says | What to do |
|---|---|
| `stuck` | nobody's change was found for a failure. `lander failures <log>` shows it. Take a change out of `ready/`, or repair the check |
| `chance`, with a text in `issues/` of its state | file it, and write `<test><TAB>#<number>` into `known.txt` of its state |
| `of_main`, with a text in `issues/` of its state | a test that main fails for one seed. File it and give it an owner within the hour; the round goes on by itself |
| a web test or a row that is lost and shall be | the finding's line as printed, a TAB and the ruling into `accepted.txt`; a web test only with the user's word |
| `takes_out` | tell the lane. The settings' `reopen` opens the issue |
| `held` | `may-begin.sh` of the settings says why: a nightly, a benchmark, a `HOLD` file |

It may be ended and started at any time: what it knows is on disk, and it finds its running jobs again. **While it runs nobody else moves main.** To land by hand, end it, land, start it: it goes on from main as it stands.

### The merge train, by hand (the user, 2026-12-14; widened 2026-12-21)

**Only while `lander run` stands still.** Its checks and their reasons are still the ones that the program makes.

The user decided this at 2:23 PM ET on 2026-12-14 ("1 yes"), on the scheduling research (tmp/research/sched/report-reconciled.md); [ruling gate2-1]. The user widened it at 9:58 AM ET on 2026-12-21 ("share the comparisons"; lane train2, [rulings train2-1, train2-3, train2-5]).

In 2026-12 the Macs were the pool's binding constraint first: a macOS gate takes 24-36 min alone and 51-104 min beside other jobs. Then the two Linux hosts were. In two days they held about 90 hours of exclusive windows, 54 of the last 80 windows, most of them an 80-150-minute FULL A/B or a whole-suite cost pair, one per lane per round. So when lanes are ready together, the integrator builds their combined merge tree and runs these ONCE on it:
- every native gate on both OSes: test, test-browser, the wpt-runner build, and check-cross-links when a member's diff needs it;
- test-verify, plain and under ThreadSanitizer, on Linux, and on macOS where `merge_gate --verify-plan` asks for it;
- the release smoke;
- the FULL WPT A/B, with its bug-finding run, timers x3 and WPT verify. In that run Crane's modules are Debug under an optimized root, so it makes every check that Crane makes in Debug alone ([#940](https://github.com/crane-casa/crane/issues/940)); they cost no time worth planning for (2,211 files on 16 runners: 54 s with them, 53 s without).

**Nothing is built on the A/B's host from its START to the end of its bug-finding run** ([ruling train-26]; docs/lessons/workflow-a-build-beside-a-wpt-comparison-costs-more-than-it-saves.md): let waiting builds in before it.

That evidence counts for every member, because the combined tree is exactly the tree that merges: main fast-forwards to it. merge_gate checks this against git (tools/merge_gate.zig, `checkTrain`). A run counts at the train's commit, or at any other commit whose git tree is exactly the train's: a train rebuilt only because a member had to merge main holds the same files, so nothing runs a second time (GitHub #745).

**A train whose tree changes by a test file keeps what ran at the earlier tree** (GitHub #825; `merge_gate`'s head says which run stands for what). When a member corrects one test:
1. put the correction on the member's branch, rebuild the train, and keep the earlier tree's folder;
2. run the corrected files' verify at the new tree: plain on both OSes, and under ThreadSanitizer on Linux (`-Dverify-files=<those files>`), about 5 minutes;
3. run again whatever had failed at the earlier tree by those tests alone; a whole test run whose only failure is a FLAKY of a corrected test, and a verify that failed by nothing but corrected tests (GitHub #852), need no second run. Nor does a verify in which the program of one test directory did not compile, for the files of every other directory, nor one in which a test failed that a later run of its file passes, for the files beside it (GitHub #944);
4. copy the earlier tree's logs and its comparison into the new tree's evidence, without its `train.txt`.

The comparison, the smoke, the cross links, the runners and the whole test runs of the earlier tree stand. A source file changed only inside its top-level `test` blocks counts as a test file (GitHub #846): give it its own run with `-Dverify-files=<that file>`. A product file that a member repairs after the shared jobs ran voids them, unless main rules that it cannot affect them (GitHub #849): an `evidence-stands` line that names the file, the EARLIER tree and the kinds of run, in each member's rulings.txt, with the suites that do reach the file run again at the new tree. A change to any other file, or a test file taken out, means every shared job again.

**How the train's A/B is read.** Its base is main, the train tree's merge base. Its list is the union of the members' lists, which is the whole worklist when any member is WIDE. Each loss, each crash and each NEW difference of the bug-finding run is attributed to a member ([ruling train2-5]; merge_gate's `attributeTrainFinding`). A member's area is its A/B plan from the A/B map at its merge base (`merge_gate --ab-plan`).
- **Exactly one member's area reaches it.** That member's gate rules on it, and the other gates note it and pass over it.
- **Several members' areas reach it** (a WIDE plan reaches every file), **or none does** (a sample file, main's own area). The finding's file is re-run in a targeted A/B at each such member's own tree, against the same base. "Own tree" means main plus that member alone, which is its tip once it has merged main. merge_gate names each missing run in a MISSING line with its exact `wpt_ab` options (`--tip-commit=<tip> --base-shared=<base> --files=<list> --steps=ab,bug,rerun`). Copy each run's out into the train's evidence. Each gate then rules on what its own tree shows. A finding that no member's tree reproduces is main's, ruled in every member's gate as any loss is.
- **The train's own tree passes the file in all three of the A/B's re-runs** (GitHub #786): no member's tree is needed. The tree holds every member's change, so a loss it does not repeat is no member's: it is ruled once, as a chance failure, in each member's rulings.txt. The report names the re-runs. A file whose record is the same on both sides (it times out on main too) counts when every re-run says of it what main's re-run beside it says. This never covers a leak, or a file that also gained a subtest. **What the bug-finding run alone failed** is run three more times on that build (`bug-rerun<N>-tip`), and three clean passes there make it a chance failure too (GitHub #810). Copy `rerun<N>-tip/journal.jsonl`, `rerun<N>-base/journal.jsonl` and `bug-rerun<N>-tip/journal.jsonl` into the train's evidence with the A/B's logs: merge_gate reads them there. A file that fails by chance twice is a bug with an owner, as anywhere.
- **A difference that the bug-finding run alone shows, and main has too, is main's** (GitHub #1262). When that build's re-runs fail the file now and then, repeat it at the commit of main that the train stands on, twenty times or more. If main fails it as well, file its issue and rule it in every member's rulings.txt with `<id>\tbug-gate\t<test>\t<subtest>\t#<issue>\t<main commit>`: no member's tree is run. The issue must be open and the commit one of main's.
- **A loss that a member takes on purpose is that member's by its own words** (GitHub #944). A departure from the specification has its row in docs/deviations.md with the WPT files it changes (golden rule 2). A lost file that a line added by a member's own diff names goes to that member's gate, or to each member's whose diff holds the line, and no tree is run for it. So the row names the file by its full path, in the commit that takes the subtest away.
- **A loss that any re-run repeats is not chance** (GitHub #853). The A/B's LOST AGAIN section says how often each lost file and subtest came back, and merge_gate takes a `wpt-loss` line for one that did only with an open issue after its key.
- **A crash is never chance** (GitHub #853). The file it is charged to is often not the one that caused it, so no re-run of that file, and no targeted run at a member's tree, clears anyone. Read the CRASHES section of the A/B's `ab-compare.txt`: it runs each crash again after the files its runner ran before it, and says how often it came again. A crash that several members' areas reach, or none does, is asked for in every member's gate, and each needs main's `<id>\tcrash\t<path>\t#<issue>` with that issue open.
- **Never write one ruling id blind into every member's rulings.txt.** Either the train's own re-runs show the loss does not repeat, or a targeted run at each member's own tree says whose it is. A targeted run takes a few minutes and keeps every loss attributable to one diff.

Counters with no key, such as leaks or STALE entries, still need the gate-wide `bug-gate *` ruling.

**What stays each lane's own, at its own tip:**
- its cost pair. A cost row must be attributable to one lane's diff, so merge_gate refuses a window at a train's tree, with a line that says so;
- its red, which comes from its own commits;
- the targeted attribution runs at its own tree, when the train's A/B has a finding that several members' areas reach or none does.

Before 2026-12-21, each member's Linux gates, TSan verify, check-cross-links and A/B also stayed its own.

**Who qualifies:**
- merge_gate refuses the lane for nothing but evidence the train will provide. Its red and cost pair pass at its own tip first.
- Its READY names its lints (`tmp/remote/ready-lints.sh <mirror>`, about 5 minutes), `zig build crane-check`, its reds with their greens, and its two consoles, all at its tip. It runs no whole test directory, no thread-checked verify and no WPT runner of its own when a train gathers: the joined tree runs them once for everybody ([ruling train-67]). A lane that hands in when no train gathers runs the WHOLE of each test directory that reaches its changed files, without a filter (docs/lessons/workflow-a-filtered-green-is-not-ready-run-every-lint-and-the-whole-suites-before-a-train-does.md).
- Git joins the members by itself. Two members may change the same file, and main may have changed a member's file since that member last merged main, when git's own merge of the two sides has no conflict and the train's merge commit holds exactly what git made (GitHub #794; merge_gate runs `git merge-tree` for each merge and names the joined files). The train's jobs run the whole of every check on the joined files. Where git has a conflict in code, one of the two lanes merges the other's tip (or main) and runs its lints and whole directories again. Docs are the exception, because no gate reads them (merge_gate's `isDocsPath`): two members may each change a section of one AGENTS.md, and the integrator settles that while building the train.
- So a lane does NOT merge main because a train landed. It merges main when `git merge-tree --write-tree <main> <tip>` says there is a conflict, or when it builds on what landed. Until 2026-12-22 every train sent every other lane back to merge it and to run everything again: on that morning eighteen builds waited, most of them such second runs.
- Their WPT areas may overlap, and WIDE members may train together ([ruling train2-5]). The train's A/B runs at the combined tree, so it measures how the members interact in a shared area. The areas only decide how its findings are attributed (above). Until 2026-12-21, disjoint areas were a qualification. On that day every in-flight lane that needed an A/B was WIDE, so under that rule no two of them could have shared one.
- A member that brings Crane's own WPT tests moves the `tests/wpt` gitlink in its merge commit and adds the tests to the worklist. The gate accepts that when the move only adds or changes files under `crane/`, the worklist and the crashtest list only gain those files' lines, and the train's A/B ran every one of them.
- At most twelve members (`train_max_members`): pairs from 2026-12-14 to 2026-12-21, then three, five since 2026-12-22 ([ruling train-14], GitHub #755), eight since that afternoon ([ruling train-28], GitHub #811) and twelve since that evening (GitHub #863). Every check is pairwise, so the bound is the only place the number appears. Raising it is main's ruling. A bigger train saves one train's jobs (about 70 minutes of macOS tests, 35 of Linux and an A/B), and one member's fault then costs every member a run: so a member has run ready-lints and the whole test directories that reach its files at its own tip first.

**The tips are joined early** ([ruling train-67], 2026-12-23). Until that night the lanes proved their tips, handed in, and only then the train built its tree. At 4:51 AM ET seven lanes were compiling the thread-checked half of their own verifies (14 to 24 GB a program) and ten wanted two WPT runners each, everything again what the train runs once: both Linux hosts had promised 160 GB, and the consoles waited behind them for half an hour. So:
1. As soon as the tips merge clean, a day's train is joined on a scratch branch, with main's own commit on top (the WPT pin, the worklist lines), an hour or more before the hand-in.
2. The shared runs start on it at once, and the first whole comparison too, beside other builds: it looks for real faults, and a loss that its re-runs do not repeat waits for the quiet comparison at the tree that lands.
3. The lanes are told which commit of theirs is in it, and they end their own copies of those runs. A repair is one commit on the lane's branch, with what it touches; the integrator puts it on top, and only what it touches runs again.
4. The train that lands is built from the same tips with the members' real messages. Its git tree differs from the joined one in documents and tests alone, so the runs stand for it.
5. What is slow and stands for one commit alone starts last and all at once, when the tree is final: the release smoke on a Mac (about 40 minutes: the program holds its commit, so nothing of an earlier tree is used again) and the thread-checked verify of the test files that changed last. `merge_gate` runs as a check while they do (`tmp/train/land.sh check`), for each finding of it costs ten minutes that the last run has to spare: on the train of 7:38 AM ET that day it asked six things that no run was missing for.
6. Every lane whose tip has grown past what another member holds is a member of its own: `git merge-base --is-ancestor <lower tip> <member tip>` is asked again for each lower lane when the tree is final.

**The joined tree is kept from landing to landing** ([ruling train-77], 2026-12-23). Joining a day's tips an hour before the hand-in still took four to five hours from the first join to the landing: every fault between two lanes was found that late, and each repair asked for its runs again. So the next batch is joined as soon as the last one is on main:
1. Each lane keeps a branch `ready/<lane>` on its newest finished commit: it compiles, its own new tests pass, its red is an ancestor. The ref only gains commits; a piece in work stays above it. Nobody asks for it and nobody hands it in. A lane has one such ref: what is not in it is not handed in (on 2026-12-24 a batch took one of a lane's two refs and landed a message that named both).
2. Right after a landing, and again about every two hours, the integrator joins these refs on main's commit (`tmp/train/b/join.sh`), lowest first. A ref that conflicts with main by itself is its lane's to settle (it merges main); of two lanes that conflict with each other in code, the later one merges the earlier one's ref. Either stays out of that tree and is in the next.
3. Every joined tree gets `zig build crane-check`, the lints and the whole Linux run (15 minutes on a host of its own); every second one its two runners and the whole comparison.
4. The lanes run no thread-checked verify and no WPT runner of their own. A lane's own gate is short, and it ends before its ref is taken: red and green, crane-check, all lints, and the whole test directories that its files reach, once. (Until 2026-12-24 the whole directories were left to the batch too. Batch 18 took two lanes whose lints and tests had been ended for it, and found their three faults one after the other, an hour each: [lesson](../lessons/workflow-take-a-branch-when-its-own-runs-have-ended.md).)
5. **The final commit only grows.** A repair found by the last runs is a lane of its own that stands on the last member and is merged on top of it; that member's line goes to the repair's lane (`<member>.lower`). So the commit that the lanes were told to merge stays an ancestor of main.
6. No lane builds on a joined tree that is not the announced final commit. Two did on 2026-12-23, and would have brought fourteen merge commits into main a second time: they were moved with `git rebase --rebase-merges --onto <final> <joined>`.

**The integrator's procedure:**
1. Pick two to twelve lanes that qualify, and note each tip.
2. Build the train tree in the integrate worktree. Each member keeps its own merge commit and message, `Fixes #N` included, and its lessons index line goes into its merge commit as usual, BEFORE the train's jobs run. The jobs must run on the tree that merges, and merge_gate lets docs differ from main only in the train tree itself. A conflict outside docs means the train does not qualify: never resolve one here, because merge_gate accepts only what git's own merge made. A conflict in a document alone is the integrator's to settle, in the merge commit itself: both members' lines stay, each in its place, `git diff --check` finds no marker left, and nothing but documents is touched - merge_gate still holds every other file of that commit to git's own merge and names the first that differs (GitHub #912). Run the gate where the WPT fork is checked out (the main checkout): git joins two moves of the `tests/wpt` pin by itself only where it can read both commits, and calls them a conflict elsewhere.
   ```
   cd /Users/bcardarella/projects/crane/.claude/worktrees/integrate
   git merge -q --ff-only main
   git merge --no-ff -q <tipA> -m "Merge lane/<a> <tipA>: ..."
   git merge --no-ff -q <tipB> -m "Merge lane/<b> <tipB>: ..."
   git rev-parse HEAD        # T, the train tree
   ```
3. Write `wpt-results/lanes/train-<T10>/evidence/train.txt` (full commit ids):
   ```
   train <T>
   member <a> <tipA>
   member <b> <tipB>
   ```
4. **Ask the gate before the first job.** Run merge_gate for each member now, with the train's directory in its evidence. The missing logs are expected. A line that refuses the TRAIN is a fault in how it was built, and it costs seconds now against every shared run later.
   **A train whose members' cost pairs are still running may start its jobs:** a late verdict costs those jobs, about an hour on four hosts, and nothing else, as long as the train is repaired on its OWN history ("Taking a member out", below). Start early only when the open rows look safe: on 2026-12-21 two trains started so, and both pairs came back over the bar.
5. Run `tmp/remote/ready-lints.sh <mirror>` and `zig build crane-check` on the train tree first: a red lint, or two lanes that git joined and the compiler does not, is known in minutes. Then run the train's jobs from the integrate worktree, on a clean tree. Write each log whole into `wpt-results/lanes/train-<T10>/evidence/`.
   - The macOS gate and plain verify, as one job. `-Dverify-files` names every member's files: the `options:` line of `merge_gate --verify-plan --tip=<tip>`, joined. Add the same verify with `-Dsanitize-thread` when any member's plan asks for macOS TSan.
     ```
     crane-remote.sh --os macos <mirror> 'zig build test -j2 -Dlaunch-seed=random --summary line && zig build test-browser -j2 --summary line && zig build wpt-runner -j2 --summary line && zig build test-verify -j2 -Dverify-files=<a's files>,<b's files> --summary line'
     ```
   - The Linux gate with both verifies, as one job (the same command, plus `&& zig build test-verify -j2 -Dverify-files=<every member's files> -Dsanitize-thread --summary line`, `--os linux`). Add check-cross-links when a member's diff changes a release build's graph.
   - The FULL A/B with its bug-finding run, timers and WPT verify, at the train tree against main, the train's merge base. Its list is the union of the members' `merge_gate --ab-plan` lists, or the whole worklist. Queue it as any lane's A/B (`crane-pool.sh queue linux ...`), and copy its out (ab.log, ab-compare.txt, bug-compare.txt, list.txt and any verify tally) into the train's evidence.
   - Then run merge_gate for each member. For every MISSING `A/B attribution` line, run the targeted A/B it prints at that member's own tree. Copy each out into the train's evidence (for example `train-<T10>/attr-<lane>/`), and copy the train's directory into each member's evidence again.
   - The release smoke, as one macOS job whose last command is the release crane's dump of the smoke page (AGENTS.md "The release crane runs before every merge"). The job's command:
     ```
     zig build crane-release -j2 -Dcpu=apple_m1 --summary line && ./zig-out/bin/crane --dump-dom 'data:text/html,<body><script>document.body.textContent=6*7</script>'
     ```
     It must print exactly `<html><head></head><body>42</body></html>` after the build. Or, when a Mac's store already holds the train tree's release crane (`tmp/remote/console-store.sh find <T>` prints a HIT whose path ends in `/crane`; lane gate3, [rulings gate3-1, gate3-2]), the smoke builds nothing. Its job's whole command is the store's verb, with the train's git tree written out (`git rev-parse <T>^{tree}`; the host has no git):
     ```
     crane-remote.sh --os macos --wall=15 <mirror> 'bash $HOME/crane-console-store.sh smoke <tree40>'
     ```
     The verb checks the entry (BUILD_INFO's tree= and zig=, SHA256SUMS, crane.modes ReleaseSafe + apple_m1), runs a clone's dump of the smoke page, and exits with the crane's status. merge_gate counts it only when tree= is exactly the train's git tree. If the job lands on a Mac without the release crane, it prints `MISS` and exits 1, and that log is no gate. Then `tmp/remote/console-store.sh get <T> <that host> <abs dir> --crane` copies it into that Mac's store (a Mac with the same toolchain only), and the verb runs again. Or build the smoke as above.
   - Merge nothing into main while they run. If main moves past the train, the train stands for nobody: rebuild it on main and run its jobs again.
6. Copy the train's directory into each member's evidence, for example `cp -R wpt-results/lanes/train-<T10>/evidence wpt-results/lanes/<a>/evidence/train-<T10>`, and the same for b.
7. Run merge_gate for each member: `merge_gate --lane=<a> --tip=<tipA>`, then b. Each must PASS. Its NOTE line says how the train stands, and the OK lines of every gate, verify, the smoke and the A/B name "the train <T10> (members ...): the tree that merges". A train A/B's finding in another member's area is a NOTE in this member's report and a ruling in that member's.
8. Merge the train as its tree: `cd /Users/bcardarella/projects/crane && git merge -q --ff-only lane/integrate && git push -q origin main`. Never merge one member alone on train evidence: the train's tree is the only tree that evidence stands for.

**Taking a member out, or repairing one, never starts the train again from main.** Branches that merged the train hold its commits, so a new history would bring them every member twice.
- Out: revert the member's merge commit on the train branch (`git revert -m 1 <merge>`). Every branch that merged the old train merges the new one as it is. Only the member that left has to keep its own side of the reverted files when it merges main later; tell it which files.
- Repaired: the member commits its fix on its own branch, and the new tip is merged on top of the train.
- Either way the train is a new tree: a new `train.txt`, the gate asked again, every shared job again. The old tree stays a good cost base for a lane that merged it, because both sides of that lane's pair hold the same code; `cost-base` rulings name it.

**A red train is split and re-run:**
1. Move the red train's directory out of each member's evidence, to `superseded/train-<T10>/` beside `evidence/`. The newest run of a gate decides, so while the red run is there it refuses every member.
2. Read the failure. If it names one member's file or test, or a train A/B's loss falls in its WPT area, that member is out: it fixes the failure and gates again. The others run the train's jobs again without it, or join the next train.
3. If it names no member, split the train: each member runs the failing job on its own, at its tip.
   - Red alone: that member owns the failure.
   - Both green alone: re-run the pair once.
     - Red again: the two members interact. Merge one; the other merges main and gates again on its own.
     - Green: the first red was a flake. File it as a bug with an owner (flakes are bugs), and the train merges on its green run.
4. A known flake in a train's run clears only when each member's rulings.txt has the `flaky` ruling, and only when no member changes the test's file.
5. **Repair a staged train on its own history, never on a rebuilt branch** (train 3, 2026-12-21). The lanes that merged the train's tree then keep one history with main, and go on.
   - A member that needs a fix: merge its new tip on top.
   - A member that leaves: `git revert -m 1 <its merge>`. To come back later, that lane merges the train, reverts that revert first, and then adds its fix: a plain merge of its branch would bring only the commits after the old tip.
   - The tree is a new one, so every shared job runs again on it.

**Measure it.** Count gate jobs and A/B windows per merge, and red trains. If red trains pass 15%, go back to pairs and fix the flakes first (the research's rule).

### The red in every merge report (the user, 2026-12-17, GH #594)

The user approved this at 9:20 AM ET on 2026-12-17. "Failing test first" was a claim in a merge report, which the integrator checked by reading the logs. On 2026-12-16 and 17 two lanes' red logs came from dirty trees, and only a reading caught them: one commit was made while crane-remote copied the tree, and one edit was never committed. merge_gate now checks the red itself (tools/AGENTS.md, merge_gate's paragraph, has the rule in full).

- **Which branches need a red.** A branch needs one when its diff changes code that `tools/merge_gate_red_paths.txt` names: src/, tools/ (but not its data files), the WPT runner's modules, build.zig, build.zig.zon, include/ and examples/. Docs, test files and gate data never need a red. A test-only branch needs none, because its tests are the change.
- **What counts as a red.** It is a crane-remote log, copied whole into evidence/, that meets all of these:
  - its header says `tree <sha> clean`;
  - it ran at a commit that is an ancestor of the tip, holds the new test and lacks the fix;
  - its output names the failing test, either as `error: '<name>' failed:` or, for a flake, as verify mode's `VERIFY FAIL <name>: batched a/b ..., alone c/d` (the failures in the repeat runs).
- **How to run one.** Run it from a detached worktree pinned at the red commit (`git worktree add --detach <dir> <commit>`). Never run it from a worktree you go on editing. A queued job copies the tree when it is placed, so an edit made while it waits ends up in the run. A DIRTY red is refused with "re-run it clean at <commit>". A red at a commit that already holds the whole fix is refused too, because the test failed with the fix in. So is a red from an earlier batch: once that batch has merged, its commit reached main through a merge, and its test passes because of that batch's own fix. A red run at a commit of main's own, such as a flake shown on main before the branch, still counts.
- **The same test must pass at the tip, by name.** The launcher prints a passing test's name only in verify mode (`VERIFY PASS <name>`). Otherwise the pass must come from a batch line of the test's suite, at a tree that stands for the tip. That line must select the test, with no filter or a `-Dtest-filter` that matches its name, and every selected test must pass with none skipped. The tip's whole `zig build test` gate does this when its suite skipped nothing, and so does a green run filtered to the test.
- **What the merge report shows.** merge_gate's PASS block quotes each red it accepted: the failing line, with its commit, and the passing line. Paste those lines into the merge report and the merge message.
- **When to ask main for `red-waived` instead.** The ruling's line is `<id>\tred-waived\t<why>\t<tree>`. Ask for it when no test can fail before the change:
  - a pure refactor with no behaviour change;
  - a performance-only change with no behaviour to fail (its cost pair is its proof);
  - coverage that already exists (name the test that pins the behaviour);
  - a deletion.

  The ruling must say why, and it binds to the tree main ruled it for, as every waiver does.
- **A main merge without the policy.** If the branch's merge base predates `tools/merge_gate_red_paths.txt`, merge_gate notes that and reads no red rule. Merge current main into the branch, as you do before reporting anyway, and the rule applies.

### The release note on every merge (the user, 2026-12-17, GH #589)

The nightly's notes read in categories ("### New", "### Breaking", "### Performance", "### Correctness", "### Fixes", "### Issues closed"), and nobody rewrites them by hand: they are the merge commits' own trailers, which the integrator writes at merge time, in the commit's body, as public text (the format and the rules: [docs/releasing.md](../releasing.md), "The release notes").

```
Release-note-category: New|Breaking|Performance|Correctness|Fixes|Internal
Release-note: **Short bold lead** (#123): one plain sentence a user can read.
 - or sub-bullets, each on a line that starts with a space
```

- **Every merge commit to main carries them**: one `Release-note-category:` line, then its `Release-note:` line(s); a merge that adds a feature and fixes a bug writes both categories, each followed by its notes. `Internal` (tooling, tests only, docs, process; nothing a user sees) takes no note and leaves the merge out of the notes.
- **A lane's batches share one entry** by giving their notes the same first line (the lead): their sub-bullets join in merge order.
- **Public text only**: no lane, ruling, host, queue, path or process word, never "the user" for the person (the same filter that cleans commit subjects; `merge_gate --check-message` and the publish step both apply it).
- **All three browsers or none**: a note that names Chrome, Firefox or Safari says what each of them does. `merge_gate --check-message` refuses one that leaves any out; the DevTools Protocol, Playwright, Puppeteer and V8 have one maker and are no comparison.
- **Check the drafted message before committing the merge**: write the message to a file and run `merge_gate --check-message=<file>`. It prints PASS, or REFUSE with what is wrong and the exact line to add. merge_gate's lane check (`--lane --tip`) cannot refuse a message, because it reads a lane tip and the merge commit does not exist yet; its PASS block ends with a reminder of the two trailers.
- A merge without a usable trailer is not lost: the publish step prints `WARNING release notes: commit <sha> ...` for each one in the nightly's log and lists its cleaned subject under "### Other changes". That warning is the gap made visible: fix the habit, not the notes.

### The real-site survey before merge (the user, GH #306, 2026-12-10)

WPT does not see what a real page does with a member it calls without feature detection. On 2026-12-10
hiding the whole-body stubs (#216) turned Airbnb's Range.getBoundingClientRect() from a NotSupportedError
into `TypeError: t.getBoundingClientRect is not a function` on every load, and every gate was green
([lesson](../lessons/workflow-hiding-stubs-before-backfilling-what-every-browser-ships.md)).

- **When:** a change that alters which members are exposed (a stub made or backfilled, codegen's
  exposure, an IDL or `[Exposed]` change), or that changes navigation or loading (navigate, history,
  iframes, fetch of documents or subresources, document abort/unload, the load event).
- **What:** load each site of the survey - YouTube home and a watch page, a GitHub issues list, Airbnb,
  Reddit, NYT, ESPN, vercel.com - through the Crane MCP (`navigate_page`, then
  `list_console_messages` and `list_network_requests`), once with the base (the nightly or main's
  release crane at the branch's merge base) and once with the branch's release crane, built as the
  release smoke builds it (`zig build crane-release -Dcpu=apple_m1` on a pool Mac) and run
  as an MCP server (`crane --mcp` over stdio, or the daemon's `--mcp-port`). Logged out, one tab, the
  same machine for both sides.
- **The merge report quotes, per site, the console errors before and after** (message and source
  location, with counts), and the network failures that changed. A new error is a finding: triage it in
  Chrome first ([lesson](../lessons/debugging-triage-a-real-site-error-in-chrome-and-an-isolated-shape-before-reading-crane.md)),
  and a TypeError for a missing member every browser ships blocks the merge until that member is
  implemented. A site that serves a challenge page (Reddit's reCAPTCHA) is reported as what it served;
  never try to get past it.

## Pool host names (renamed 2026-12-15)

The pool's machines were renamed on 2026-12-15 (the user, 2:39 PM ET: "I want to rename the server1 and
server2 to linux-1 and linux-2 and chat, chat2, chat3 to macos-1, macos-2, macos-3", then at 2:55 PM ET:
"chat2 is now macos-3 and chat3 is now macos-2" - the Mac minis take the lower numbers). Scripts, tools,
docs and rules use the new names; what was written before keeps the old ones - lessons, handoffs,
held-files.md, wpt-results/, logs, evidence, commit messages, and the rows already in
tools/wpt_generation_hosts.txt. They are the same machines:

| Before 2026-12-15 | Since | Machine |
|---|---|---|
| `server1` | `linux-1` | Linux, x86-64 (Ryzen AI Max+ 395, 32 threads) |
| `server2` | `linux-2` | Linux, x86-64 (Ryzen AI Max+ 395, 32 threads) |
| `chat.local` (`chat`) | `macos-1.local` (`macos-1`) | Mac, M4 Pro, 14 cores, 64 GB |
| `chat3.local` (`chat3`) | `macos-2.local` (`macos-2`) | Mac mini, M5 Pro, 18 cores, 64 GB; the release signing Mac |
| `chat2.local` (`chat2`) | `macos-3.local` (`macos-3`), and `macos-4.local` (`macos-4`) since 2026-12-31 | MacBook Air, M2, 8 cores, 24 GB |

The Air was renamed once more on 2026-12-31 (the user: "I want to rename macos-3 hostname to macos-4"). The name macos-3 is
another machine's since then, which is not in the pool: what names `macos-3` from before that day means the Air.

A console or base store frozen before the rename records the old name (BUILD_INFO `host=`, `copied_to=`,
an A/B store's MANIFEST): `perf_bench window` and `wpt_ab` read an old name as its machine's
(`tools/window_common.zig`, `canonicalHost`). The GitHub self-hosted runner runs on linux-2 with the label
`crane-linux-2` (`crane-server1` before; [ruling rename1-1]); it keeps its registered name `server1` until it
registers again (`crane_release install-runner` names it `linux-2`): GitHub has no call that renames a runner.

## Timed windows: the window queue (2026-11-20)

A timed window needs a quiet host, with no build and no other window running beside it. Timed windows are a
FULL A/B with its bug-finding, rerun and verify steps, a cost window, and a generation sweep. Do not ask the
integrator for a window any more: **send READY = enqueue your window**, then wait for it with ONE background
command.

```bash
tmp/remote/crane-pool.sh queue linux-1 maj1-l ab --est 90 \
  --note 'FULL A/B tip-b738e997e62 vs gen 233 + bug + rerun + verify' \
  'TIP=$HOME/crane-work/maj1-l-bins/tip-b738e997e62 G=$HOME/crane-frozen/main-ace97d9c1e bash .maj1/window.sh'
tmp/remote/crane-pool.sh queue-wait linux-1 maj1-l   # follows the log; exits with the window's rc
```

- **The keeper runs your window when its turn comes.** Each host runs a keeper (`~/crane-wq.sh`). It closes
  the host to new jobs and waits until the running builds and WPT runs have ended and the 1-minute load is
  under the host's gate (linux-1 6, macos-1.local 3). Then it closes the host for your mirror and runs your
  command in `~/crane-work/<mirror>` exactly as `crane-pool.sh wpt` does:
  - the command runs detached;
  - its log is `~/crane-work/<mirror>/tmp/crane-pool-run-<id>.log`, with the exit status in `<log>.rc`;
  - `CRANE_POOL_MIRROR` and the host's `CRANE_POOL_PAIR` are exported;
  - an `ab` or `sweep` window starts on a fresh wpt serve.

  When the window ends, the host opens, or the next window takes it.
- **Kinds:** `ab` is a FULL A/B and its steps (linux-1). `sweep` is a generation sweep. `cost` is a perf_bench
  pair and runs on macOS only (macos-1.local). `short` is anything else that needs a quiet host. Give `--est` in
  minutes. Give a `--note`: held-files.md shows it in place of the command.
- **Work that needs no quiet is a `job`, not a window** (lane drain2, [ruling drain2-2], 2026-12-10): a deletion,
  a release dry run, a load-stress run that makes its own load. `crane-pool.sh queue <host> <mirror> job ...`
  takes the same options and `queue-wait`. The keeper never drains or closes the host for a job:
  - it starts the job as soon as no window holds the host: at once on an open host, otherwise at the next
    handoff, before the next window drains;
  - the job runs beside the builds;
  - a window's drain waits for a running job as it does for a build.

  So a job never runs inside someone's window, and windows that follow each other cannot starve it. On linux-1 in
  12-03..09, 33 short windows drew 16.4 h of drain, most of them work that timed nothing.
- **The Linux hosts have roles** (lane drain2, [ruling drain2-2], 2026-12-10):
  - linux-1 is the **window host**: generation sweeps, A/Bs and the frozen and A/B base stores. It takes no lane
    builds (`tmp/remote/pool/nobuild/linux-1`), except for a mirror pinned there.
  - linux-2 is the **build host**: lane Linux builds and targeted tests. It takes no windows
    (`pool/nowindow/linux-2`), so it never drains, and `queue` refuses a window there.
  - A mirror built on linux-2 follows its window to linux-1: `queue linux-1 <mirror> ...` copies the mirror's
    zig-out, tmp/ and `<mirror>-bins` from its home first, as a build that lands on another host brings them. It
    refuses while a job of that mirror still runs on its home.
- **A job with no `--os` goes to its mirror's OS, and a new mirror to Linux** (same ruling; lane compute1's rank 1:
  87-110 Mac slot-hours a week of targeted tests ran on the Macs only because macOS was the default, at 5-7 min each
  against about 2 on Linux). A command that needs macOS stays there:
  - `leaks --atExit`, MallocScribble, check-ios, an apple_m1 console, or a command naming perf_bench;
  - a new mirror named as the pool names its macOS mirrors: `<x>-m`, `<x>-m<N>`, `<x>-c`, `<x>-c<N>`.

  Any other macOS repro or macOS gate in a new mirror says `--os macos`.
- **The command runs in the foreground until its work is done**, so never use `&` without `wait`. The window
  ends when the command exits.
- **A release dry run takes whichever hosts are free** (the user, 2026-12-09 8:02 AM ET: "go 1+2"; lane drain1;
  a `job` since lane drain2: it no longer drains or closes its Linux host):
  `crane-pool.sh dryrun <mirror> --commit <full sha> [--est <min>] [--note '<text>'] [--script <file>]`.
  - It queues the dry run as a short window on the Linux pool host where a window queued now starts first, by
    each keeper's `crane-wq.sh waits`. Only a host that can build the release counts: the release root, the Sentry
    files and sentry-cli, the Linux V8 archives, llvm-objcopy 21 and the arm64 emulator. When none can, it refuses
    and says what each host lacks.
  - At its start, `crane_release` builds the macOS targets on the free Mac among the pool's macOS hosts
    (`CRANE_MAC_HOSTS`): ready, held by no nightly or other dry run, and with the running window that ends first.
    It holds only those two hosts.
  - The default script, `tmp/remote/release-dryrun.sh`, fetches the commit, builds the tool from it and runs
    `crane_release nightly --dry-run --commit=<sha>`. A lane's own `--script` gets the sha as `$1`.
  - The nightly keeps its hosts (linux-1, macos-1.local), its timer and the CI runner.
- **A build and a CI job never run beside a window.** Every window's drain waits for them. A CI job beside a window
  at CPUWeight=idle (#13) was reverted on 2026-12-09 (lane drain1, [ruling drain1-9]). The idle weight was not honoured
  against windows, and even placed as siblings, idle builds that went wide slowed a full WPT run's files 1.5x at p95
  and timed one out ([lesson](../lessons/workflow-a-cgroups-idle-weight-yields-only-to-its-siblings.md)).
- **Builds are not starved between windows.** Before each drain, the keeper opens a BUILD GAP when build jobs
  were already waiting for that host (`crane-remote.sh` records which hosts each waiting job could take). The
  host stays open until those jobs have their slots, for at most 15 minutes (`WQ_BUILD_GAP_MAX_MIN`). Then the
  drain starts and waits for them to finish. A build you ask for after the gap began waits for the next
  handoff.
  - The gap is for jobs that have nowhere else to go (lane drain2, [ruling drain2-1], 2026-12-10). Every job
    carries an estimate from `tmp/remote/pool/jobs.log`: the longest of its mirror's last three successful runs of
    the same build steps, else the steps' or the kind's 75th percentile. A job whose estimate does not fit a gap's
    minutes left takes a free slot on another host instead, and does not count as waiting for the gap's host while
    such a slot exists.
  - With no other free host, the job is admitted as before. Pinned jobs and other jobs bound to one host never
    move.
  - Lane drain2's replay of 12-03..10 found that refusing non-fitting jobs outright moves time from windows to
    builds on saturated Macs (about 1 drain minute saved for every 3 build minutes of extra waiting), so the gap
    never refuses a job that has nowhere else to go.
- **A window that is not moving is reported.** Ten minutes after the window starts, and every ten minutes after
  that, the keeper looks for CPU use in the window's process tree, or a changed file under your mirror's
  `tmp/`, `wpt-results/` or `-bins/`. If it finds neither, it writes `ALERT <time> <host> <mirror>: window
  not moving (<evidence>)` to held-files.md. A window that runs past twice its `--est` gets an ALERT too.
  Windows closed by hand get the same check.
- **The keeper writes the window lines itself:** QUEUED, DRAIN, WINDOW START, WINDOW END, HANDOFF and OPEN go to
  held-files.md. Your own END line carries the results.
- **To see or change your window:** `crane-pool.sh queue-list <host>` shows the queue, the window running now
  and its last movement check. `queue-drop <host> <mirror>` withdraws your window, and `--cancel` stops it while
  it runs. `--after <mirror>` holds your window until that mirror's window ends.
- **The integrator's controls:**
  - `queue-order` sets the order; the default is first come, first served.
  - `queue-pause` / `queue-resume` keep a host open for builds.
  - A `crane-pool.sh close` by hand always wins over the queue until `open`.
- **A window script started any other way (plain ssh) exports `CRANE_POOL_MIRROR=<its mirror>` before it
  sweeps.** Without it, `crane-measure.sh` takes the mirror from the runner's path, then from the working
  directory. The shared WPT tree's path names "main", so a FULL sweep there waits for its own window (lesson
  workflow-timed-windows-go-through-the-window-queue.md). `crane-measure.sh mirror <runner>` tells you which
  mirror a sweep will read as.

## Pool admission: memory, disk and the hosts' shared resources (GH #440, 2026-12-14)

Slots bound how many jobs a host runs. Three budgets bound what those jobs may hold. Lane pool440 measured all three
([rulings pool440-1, -2]; lesson
[workflow-a-hosts-swap-is-three-budgets-...](../lessons/workflow-a-hosts-swap-is-three-budgets-memory-reserved-disk-written-and-cleanup-that-ran.md)).
The scripts are in tmp/remote, and each has a dry self-test.

### Memory: the zig shim's ledger

- **Every `zig build` reserves memory.** That covers a pool job, CI and the daily builds, since all of them go through
  `~/crane-bin/zig`. The reservation is a file `~/crane-mem/<pid>`, which lives exactly as long as the build:
  `heavy roots x HEAVY_GB + j x ROOT_GB`.
  - A heavy root is a release compile that one process holds whole: wpt-runner, wpt-runner-bug-finding, gc-bench,
    install, crane-release, crane-lib-release and wpt. Under `-Dwpt-runner-release` or `-Doptimize=Release*`, the
    console steps count too.
  - `-Dsanitize-thread` sizes every root as ROOT_GB_TSAN.
- **The build's -j is what fits.** It gets the fair share (at most JOB_J_MAX), or less when that is all that fits
  beside the other live reservations and the memory already in use.
- **When it waits.** A build waits, oldest first, only while not one root fits, or while its heavy part does not
  fit. Its stderr and `~/crane-waits.log` (`mem-wait`) say so. A build never waits when nothing else is reserved.
- **Every admission is on record:** `~/crane-waits.log` gets a `mem-admit` line for each build: its j, heavy roots,
  the reservations and memory in use it saw, the room left, and how long it waited. A zig build started inside one
  gets a `mem-nested` line.
- **Starting sizes** (main's values in `~/crane-zig.conf`, measured on 12-14):

  | | ROOT_GB | ROOT_GB_TSAN | HEAVY_GB | HEADROOM_GB | JOB_J_MAX |
  |---|---|---|---|---|---|
  | Linux | 2.5 | 14 | 15 | 12 | 16 |
  | macOS | 8 | 12 | 18 | 8 | 4 |

  The measurements behind them:
  - Linux Debug roots average 1.5 GB at a build's peak; the largest is 5.1 GB.
  - TSan roots are 9.4-13.4 GB.
  - Linux release roots are 13.1-15.0 GB; macOS release roots are 15.5-17.4 GB.
  - macOS Debug roots are 6.6-9.6 GB.
- **Re-deriving the sizes.** Every job's line in `pool/jobs.log` carries its measured memory in columns 10-13: the
  peak resident sum of its process tree, its largest process, the ledger's j, and its mode. crane-remote's helper
  samples the tree every 5 s, and the job log's trailer says it: `crane-remote: memory: peak <N> MB resident ...`.
  - The integrator runs `bash -c '. tmp/remote/pool-lib.sh; pool_mem_sizes 7'`:
    - every Monday;
    - after a toolchain, V8 or build-graph change that adds roots;
    - whenever a host swaps (see the keeper's events and sar).
  - It prints, per OS: HEAVY_GB as the p95 of release jobs' largest process; ROOT_GB_TSAN as the same for TSan jobs;
    ROOT_GB as the p90 of a Debug build's peak over its j.
  - A size off by more than 10% from `~/crane-zig.conf` is changed there, on every host of that OS, and the change is
    named in held-files.md.
- **A capped scope still swaps the shared disk.** The ledger sizes what a build may hold in the host's memory. A
  memory-pressure test in a scope with `memory.high` (systemd-run --user --scope) reclaims its own pages into swap,
  however much the host has free. On 12-14 from 2:30 AM ET, lane oom422's capped scopes (12 GB peaks, 1.6-6.8 GB of
  swap each, two or three at once) filled linux-2's 8 GB swap file with 55-95 GB still available, and put that I/O
  on the disk every lane waits on (#445). The rule ([ruling pool440-6], and af-common's census rule): one capped scope
  per host, with `MemorySwapMax=0` (`~/crane-census.sh --mem-high` sets it). The keeper raises an ALERT for a capped
  scope that holds over 256 MB of swap. A later step could charge a capped scope's swap allowance in the ledger, or
  refuse swap to every lane scope by default.
- **The proof** that the ledger holds is a full gate round on linux-2 at the admitted maximum:
  - no swap-out;
  - no major-fault spike;
  - no direct reclaim in the gate jobs' own cgroups.
  sar's host-wide figures are read beside these. Host-wide direct reclaim also comes from page-cache fragmentation
  (compaction stalls at 70+ GB available). Only the kernel's watermarks fix that: tmp/remote/server-memory-sysctl-root.sh,
  the user's to run.

### Disk: the budget trim

- **What runs it.** `~/crane-cache-trim.sh` replaces the free-space wipe, and `~/crane-cache-wipe.sh` is now a stub
  that runs it. The keeper's host guard runs it every hour, never while the host is closed for a timed window. Its
  log is `~/crane-cache-trim.log`, with free disk measured before and after every run.
- **Its rules:**
  1. A cache not built on this host for 3 days goes.
  2. Over the host's budget, the least recently used cache goes first. A cache used in the last 6 h is spared,
     unless free disk is under 15%. Budgets: linux-1 150 GB, linux-2 800, macos-2 350, macos-1.local 200, macos-4 150.
  3. A warm slot's cache over the mirror cap (200 GB Linux, 150 macOS) is reset between lanes, at `warm-slot.sh
     release`. At a job's start the reset is only a backstop: crane-remote's helper resets a mirror's cache past 1.5x
     the cap ([ruling pool440-5]), so an active lane just over the line is not sent cold mid-gate.
  4. A mirror's tree and -bins go from a host it does not live on (`~/crane-trim-away`, written from pool/home on the
     Mac) once they are untouched for 7 days.
- **What it never touches:** a cache in use (a slot or its lease, a window of its mirror, a process that names it or
  works in it), main, costbase-*, abbase-*, daily-*, safari-weekly, and a pinned mirror on its pin host
  (`~/crane-trim-keep`).
- **`crane-cache-trim.sh plan`** prints what a run would remove.

### Shared kernel resources: conntrack

- **The guard.** The keeper writes the host's conntrack count to `~/crane-wq/conntrack`, and the probe reports it as
  `ct=`.
  - Over 60,000 the probe says `serve=conntrack`, so WPT placement starts no run there.
  - The keeper raises an ALERT that names the processes with the most sockets. Every new "table full" kernel line
    raises one too, and so does a memory-capped user scope holding over 256 MB of swap (see "A capped scope still
    swaps the shared disk" above).
- **A census runs through `~/crane-census.sh`,** which carries the af-common census rule:
  - one connection-heavy (`--net`) census per host;
  - conntrack and available memory checked before every round, stopping above 60,000;
  - a time bound checked each round;
  - memory-pressure rounds (`--mem-high`) in their own scope with no swap;
  - the kernel log read at the end.

## Generated files go in `tmp/`

Everything you generate that isn't source or a committed doc goes in `tmp/`
(gitignored):

```
tmp/summaries/   session summaries, reports
tmp/analysis/    investigation notes
tmp/plans/       design docs, decision logs
tmp/debug/       test output, traces
tmp/scratch/     everything else
```

Project root is for committed docs only (README, CHANGELOG, CONTRIBUTING). Put
something there only if the user explicitly asks for it.

**Background jobs**: use `$CLAUDE_JOB_DIR/tmp` instead — parallel jobs clobber
each other in `/tmp`.

## Clean up as you go: the details

Applies to: build caches, `/tmp` clones and scratch directories, git worktrees
and their branches, crash dumps, throwaway databases, captured logs and profiler
output, and anything under `tmp/` you have finished reading.

Concretely, while working:

- **Finished with a measurement?** Delete the logs it produced. A `leaks` or
  `heap` dump is worth keeping until you have extracted the number, and worthless
  after.
- **Read a `perf` recording before its program goes.** On the pool's Linux hosts
  `perf record` keeps no copy of what it measured (`~/.perfconfig`:
  `record.build-id = no-cache`; the copies in `~/.debug` had grown to 160 GB on two
  hosts, 2026-12-27). Once the program at that path is deleted or built anew,
  `perf report` prints bare addresses. `perf buildid-cache -a <program>` keeps one
  that is still needed; delete it with `perf buildid-cache -r <program>`.
- **Switched approach?** The artifacts of the abandoned one go now.
- **Spawned load generators, servers or background jobs?** Kill them in the same
  step that stops needing them, and verify with `pgrep` rather than assuming.
- **Long session?** Check disk periodically — `df -h /` and
  `du -sh /tmp/* 2>/dev/null | sort -h | tail -5`. Do not wait to be surprised.

Build caches are the big one. `~/Library/Caches/crane-z16-cache` reached **31 GB** in a
single session; deleting it returned 398 GB free to 429 GB. It is worth keeping
while you are still building and worth deleting the moment you are not — a cold
rebuild is ~10 minutes, since V8 itself is prebuilt.

Before reporting a task complete, verify rather than claim:

```bash
git worktree list          # only the checkout you expect
pgrep -fl 'gc_bench|wpt_runner|zig build'   # nothing of yours running
du -sh /tmp/* 2>/dev/null | sort -h | tail -5
```

## When in doubt

1. **Have you committed recently?** If you have working changes, commit them now.
2. **Creating files?** `tmp/`, unless asked otherwise.
3. **Which subsystem?** Check the file path and imports.
4. **Spec work?** Read the complete section from `specs/whatwg/<spec>.md` or `specs/w3c/<spec>.md` (fetch it there first if it is missing or six months old).
5. **Engine work?** Read the code and measure.
6. **Check dependencies** in `src/` before mocking anything.
7. **Look at existing tests** for patterns in similar subsystems.
8. **Inventing a mechanism?** Check how V8, WebKit, Blink or Gecko do it
   first - see "Stuck on HOW" above. If they have a name for it, use theirs.


## Golden rule 2 before 2026-12-16 (history)

Until 2026-12-16 golden rule 2 read "Browsers decide - unless they are only behind the spec": where the spec text and the browsers disagreed, a newer spec shipped by any one browser (or lagging with implementer support) was implemented; otherwise the browsers' behaviour won, with the majority of Chrome, Firefox and Safari breaking a split, mechanism by mechanism when all three differed; and Crane kept spec behaviour the browsers merely had not caught up with (the user, 2026-10-08, refined 2026-10-17 and 2026-12-02). On 2026-12-16 the user replaced it: "stop following the browser majority. I want you to select the best solution", including against the spec ("B"). Rulings made under the old rule stand until someone revisits them; a lesson or comment that cites "golden rule 2" before that date means the old rule.
