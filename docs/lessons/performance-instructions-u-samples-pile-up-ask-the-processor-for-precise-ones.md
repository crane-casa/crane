# Performance: `instructions:u` samples pile up behind a slow instruction - ask the processor for precise ones

**Date**: 2026-12-23
**Lesson**: To see where the instructions of a loop go, sample AMD's IBS operations (`ibs_op/cnt_ctl=1,swfilt=1/u`), not `instructions:u`: the latter names the instruction that waited when the counter's interrupt came in.

**Why**: A counter that overflows raises an interrupt, and the interrupt is taken where the processor happens to be some dozens of instructions later: behind a load that missed, a locked instruction or a store that could not be forwarded. With one sample in 100,000 instructions the profile looks like a profile of instructions, and is one of stalls. IBS tags one operation as it is dispatched and reports that one.

**What Happened**: A profile of `document.createTreeWalker()` by `perf record -e instructions:u` put 35 per cent of the binding's callback on one `cmp`, 8 per cent of the whole on V8's `TryAllocateEntry` and 10 on the heap's `allocSized`, and nothing to speak of on the two functions that set the walker up. By IBS each instruction of the callback had the same 0.6 per cent, `TryAllocateEntry` 2.2 and `allocSized` 4.3; the set-up was 11 per cent, 300 instructions, and that is what was worth repairing. The `cmp` was a store-forwarding stall: cycles, not instructions, and a thing to repair too, but another one.

**Fix**: On our Linux hosts (AMD, `perf_event_paranoid` 1), for a running crane:

```bash
perf record -N -q -e ibs_op/cnt_ctl=1,swfilt=1/u -c 100000 -p <pid> -o out.perf -- sleep 4
perf report -i out.perf --stdio --sort symbol | head -60          # the share of each function
perf script -i out.perf -F ip,sym | grep <function>               # and of each instruction of one
objdump -d --no-show-raw-insn --start-address=0x... --stop-address=0x... crane   # with no -S: source lines take minutes
```

A function's share times the instructions of one turn of the loop (counted by `perf stat` over two lengths of it) is how many instructions it runs. `cnt_ctl=0` samples cycles instead. `-N` keeps perf from copying the binary into `~/.debug`, which had grown to 35 GB on one host. A counting console has no symbols (`.strip`): build it once with them for a profile.

**Takeaway**: **A profile by `instructions:u` shows where the processor waits. For where it works, sample dispatched operations, and read cycles beside them as a second question.**
