# Performance: What ran seldom in training is not what pages run seldom

**Date**: 2026-12-24
**Lesson**: A compiler that is given counts takes them for all that a program will ever do. Counts from training pages say which code runs, and which way a branch goes there. That a path ran only now and then in them says nothing about the page whose whole work it is.

**Why**: LLVM's limits are made for counts that were taken of the workload itself. What adds up to the last 0.005 % of them is moved out of its function, to the far end of the program, though it ran.

**What Happened**: The release got a profile that was recorded on pages of its own (GitHub #790), and the performance suite, none of whose pages is among them, showed what that means for a page that nobody trained on. A loop over `closest()` spent nearly a third of its callback's instructions in a part of it that lay tens of megabytes away from the rest, because the training pages had called it a few hundred times. Of the 5,785 functions of the bindings that the training ran, 1,840 stood in two places like that: the entry in one, everything after it in the other. The counts were right. What they were taken for was not.

**Fix**: `-mfs-psi-cutoff=0` (tools/release/counted_profile.zig `with_counts`): a block stands apart when it never ran, and only then. Rows of the suite that were more than 3 % slower than without a profile went from eleven to eight, and the mean stayed.

**Takeaway**: **When you hand a tool a sample, look at what it does with the rare part of it, not only with the common one: "seldom here" and "seldom" are two facts, and the defaults know one.**
