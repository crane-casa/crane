# Testing: Hold a bulk path to the per-character path in the same binary, with positions and errors

**Date**: 2026-12-21
**Lesson**: A fast path that batches what a state machine does one step at a time is proved by a differential test against that state machine in the same binary - a switch that turns every bulk path off - comparing the tokens AND the input's line, column and offset at each token AND the parse errors, over the conformance inputs, inputs that put each special character at every offset of a vector block, a seeded fuzzer, and a streamed input split at every offset. Trees alone do not see what a batch loses.

**Why**: html5lib's tree-construction tests compare trees. A batch that skips a per-character side effect - a parse error the input stream reports, a line count, a CR's pairing with the LF after it - builds the same tree and passes all 1,800 of them. Only a comparison that records the side effects sees it, and only the per-character path in the same build can say what they should be.

**What Happened**: Lane parse2 (GitHub #651 B1) added SIMD runs, a tag fast path and UTF-8 runs to the HTML tokenizer, behind `Tokenizer.fast_paths` (false: the spec's state machine alone, character by character). tests/html/parse2_tokenizer_bulk_test.zig records each token with the input's position and every parse error, for both settings, and compares.
- Its red run, at main's batching (parse1's data-state runs and attribute-value batches), already failed: a control character inside a batched run (0x01, 0x7F) reached the tree with no control-character-in-input-stream parse error, where the per-character path reports one. The html5lib tree test had passed throughout.
- The new runs stop at every character the input stream reports (controls, C1, noncharacters, surrogates, anything that is not UTF-8) and leave it to the per-character path: the comparison is clean on aarch64 (macOS) and x86-64 (Linux).
- The same switch gave the engaged counters their reference: with `fast_paths = false` every counter must stay 0.
- Two existing tests asserted an order through token granularity (script data one character per token, "é is never batched"); they now record a text node's text at its making as well as at each change, and each keeps a case whose text still grows after its node is made.

**Fix**:
1. Put every bulk path behind one runtime switch on the object that runs them; the reference is the switch off, in the same build, never a copy of the old code.
2. Record what the per-character path does besides its output: positions at each token, every error with its position.
3. Inputs: the conformance suite's inputs; each special character (the stop characters, CR, NUL, controls, 2-, 3- and 4-byte UTF-8, invalid bytes) at each offset of a 16/32/64-byte block in each kind of run; a seeded fuzzer from pieces that reach every state; a streamed input split at every offset.
4. Check the batch's promise to its consumers on every batch the test sees (here: no whitespace first, no NUL or CR, valid UTF-8), and in Debug builds check each vector scan against the scalar one.

**Takeaway**: **A batch is proved against the per-character path in the same binary, comparing positions and errors as well as tokens - a tree comparison passes a batch that silently drops a side effect.**
