# Testing: Two browsers are compared when each did the same work: have the page say how much it did

**Date**: 2026-12-26
**Lesson**: Three figures of other browsers were wrong in one night, and none of them looked wrong. "Ten busy tabs of Chrome hold 760 MB" was one busy tab and nine that did nothing. A promise in Firefox took 7,500 instructions, and takes 2,900. The longest stop of Chrome was read off a clock that had counted a tenth of a second for the two seconds that the page took.

**Why**: A page, a driver and a flag that are harmless for one browser change what another one does:

- **Hidden tabs.** A page took its turns by `setTimeout`, for two seconds. Chrome and Firefox hold the timers of a tab that nobody sees back. Of ten tabs with that page the last took 390 turns and the others 10 to 28 each, while each of Crane's ten took over 200.
- **The driver.** Firefox was opened over WebDriver BiDi and asked for the page's text. Such a session asks for the stacks of what a page does later (remote/shared/Realm.sys.mjs, `enableAsyncStack`), which Firefox 162 takes for no other page (`javascript.options.asyncstack_capture_debuggee_only`): one for every promise.
- **Virtual time.** `chrome --dump-dom --virtual-time-budget` is a fine way to wait for a page and count its instructions. `performance.now()` is virtual there as well: a page of two seconds told 39, 99 and 136 ms in three launches. Nothing that a page measures with it is a time.

**What Happened**: A choice for all tabs of a process (GitHub #1178) was weighed against what Chrome holds with ten such tabs, 760 MB. Crane held 716 to 952, so its larger form was said to hold more than Chrome. When the same page was to be counted in Firefox, its ten tabs held little more than one, and only then did anybody ask how many turns each tab had taken. With the same thousand turns in every tab Chrome 160 holds 2,300 to 2,900 MB, Firefox 162 2,000, and Crane 760. The figure had stood in an issue.

**Fix**:
1. Give the work a number and not a time: so many turns, so many objects. Turns that have to go on in a hidden tab are messages (`MessageChannel`), which no browser holds back.
2. Let the page say what it did: its count, and its own time from its first turn to its last. Print both beside every figure, and compare two rows only when the counts agree.
3. Open the page as a person would, by an address on the command line or from another page, and let it report by `fetch` to the server that sent it. No driver, no evaluation, no virtual time.
4. Count from the moment when the page is asked for to its report, for all processes of the browser (`perf stat --control`), and memory with a page that several processes share counted once (`Pss_Anon`).
5. Check one figure against another way of counting it: the suite had the promise in Firefox at 3,300.

**Takeaway**: **A figure of another browser that suits the question gets the same doubt as one of your own that does not. Ask how much work was done before you ask what it cost.**
