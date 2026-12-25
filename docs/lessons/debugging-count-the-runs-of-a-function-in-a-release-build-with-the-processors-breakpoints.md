# Debugging: Count the runs of a function in a release build with the processor's breakpoints

**Date**: 2026-12-25
**Lesson**: `perf` sets a hardware breakpoint at a function of a frozen release console and counts every run of it, or lists each with its callers and its arguments, at the cost of a microsecond a run: no probe has to be built, and nothing is sampled.

**Why**: A profile says what a function costs together, not how often it runs. "1.6 G instructions in styles" may be many styles or dear ones, and only the count, held against another browser's, says which. A console with a counter in it takes half an hour to build, and a debugger that stops at each run is far too slow for 70,000 of them.

**What Happened**: The styles of a recorded load of rottentomatoes.com cost a sixth of the page's thread (GitHub #1121). Counted on the console that was there, the load made 71,000 to 74,000 of them, where a trace of Chrome's named 35,600 elements for the same load. The list had the element of each run in a register, so its script said how often an element's style was made again, in which burst, and from where; two bursts of 9,000 were every element of the page. Held against the page's changes just before each burst, they were a `<legend>` that comes with a cookie banner's window (GitHub #1408).

**Fix**: On Linux. The address is what `nm` says, where the program is linked at a fixed place (`readelf -h`: `EXEC`; for `DYN`, run it under `setarch -R` and add 0x555555554000):

```bash
a=$(nm crane | awk '$3 == "dom.style.engine.resolveOne" {print $1}')
perf stat -e mem:0x$a:x:u -- ./crane ...                                    # how often
perf record -m 128 -e mem:0x$a:x:u -c 1 --call-graph fp --user-regs=di,si,dx,cx,r8,r9 -o p -- ./crane ...
perf script -i p -F tid,time,ip,sym,uregs                                   # each run: when, by whom, with what
```

The processor has four such breakpoints, so four functions can be counted in one run. Which register has which argument is read once from the disassembly of the first lines (Zig orders them by itself). `-m` needs a buffer that the limit for locked memory allows. A function that was inlined everywhere has no address: take its caller.

**Takeaway**: **Before you make a function cheaper, count how often it runs beside a browser that does the same work; the release build that you have can say it now.**
