# Performance: Sample each load with its latency before you cut instructions

**Date**: 2026-12-22
**Lesson**: When a row is level in instructions and over in cycles, the instructions are not the cause. Sample the loads with how long each took, and look for a chain in which every load waits for the one before it.

**Why**: A processor runs a few hundred instructions ahead, so independent misses overlap and cost once. A chain of misses, where each address comes out of the load before, does not overlap at all: its cost is the sum. Neither an instruction count nor a profile by function shows the difference; a sampled load with its latency does (AMD's instruction-based sampling, `perf mem record`; Intel's load latency events).

**What Happened**: getElementById() took 1.11 times Chrome's instructions and 1.34 times its cycles over a page of 3,000 IDs. The samples showed one chain: the table of attribute values, for the text's number (19 cycles); the map from that number to the element (18); the element's object (35), only to read where its node is; and the node (33), for its wrapper. Two of the four existed because one table answered with a key for the next.

**Fix**: The map's place is chosen by the text's own hash, which the caller's string already keeps, and it names the node itself. The text is compared once, with the record of the place that was found. The first and the third load are gone, and the two that are left are the ones any engine has.

**Takeaway**: **Count what a look-up waits for, not what it does: write the chain of its loads down, and make each table answer with what the caller reads next, not with the key of another table.**
