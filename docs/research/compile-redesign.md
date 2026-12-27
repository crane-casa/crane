# How Crane is compiled: the design

December 26, 2026, for [#1453](https://github.com/crane-casa/crane/issues/1453). Figures are of commit `2b527ac0d` with `-j2`, unless a line says otherwise. Work is counted in retired instructions of the build and all of its children; memory is what all processes of the build held at one moment. "Measured" and "estimated" are said of every figure that matters.

## In three minutes

**The goal:** every documented build stays under 12 GB, needs at most half of today's instructions, and the shipped program stays as fast.

**What is wrong today.** Zig compiles a program as one piece, so each of Crane's programs holds the whole browser in memory, and LLVM holds it a second time, larger. On x86-64 Linux a cold `crane-release` takes 22.5 trillion instructions and 41 GB. The analysis of Crane's code is not the trouble: it needs 2.6 GB. The trouble is what comes after it:

- LLVM gets the whole program at once and keeps it while it optimizes, and once more at the link, while eight threads write machine code.
- About half of a release's work goes into debug information, most of it before LLVM begins. One fault in the compiler's own library makes that time grow with the square of the number of inlined calls.
- The test loop compiles the browser twice: once for the tests, and once for a program that runs for a fifth of a second to write V8's start-up snapshot.

**What we do.** The programs stay as they are, one analysis for each. What follows the analysis is cut:

| # | Step | What it saves | State |
|---|---|---|---|
| 0 | **A memory budget.** Each heavy step says what it needs, the build runs only what fits, and a check fails at 12 GB and keeps the figures. | Two large compiles no longer stand side by side: the test loop on arm64 Linux 21 to 12 GB, on a Mac 14 to 7 (measured) | next |
| 1 | **Debug information only where somebody reads it.** None on our own machines, none by default where LLVM makes the code of a person's Debug build, all of it by one flag. What ships keeps names, lines and inlined frames. | Cold release 22.5 to 13.3 trillion and 41 to 19 GB (measured) | the option is made |
| 2 | **One small program for the snapshot,** the engine's adapter and V8 alone, in place of a second browser. | That program after one changed line: 550 to 30 billion instructions and 2.3 to 0.8 GB on x86-64 Linux, 1,002 to 33 billion and 9.4 to 0.5 GB on arm64 Linux, 982 to 42 billion and 6.4 to 0.8 GB on a Mac (measured) | made, being tested |
| 3 | **Fewer inlined calls in a Debug build:** 201 small functions are inlined for speed, which only a release needs. | A Debug build with all debug information on arm64 Linux: 10.2 to 2.3 trillion (measured) | made, being tested |
| 4 | **Zig's analysis and LLVM in two processes,** one after the other. | The larger of the two counts, no longer their sum: a test program on arm64 Linux from 12 GB to about 9 (the two halves were measured on a Debug `crane`: 2.8 and 8.7 GB) | to do |
| 5 | **LLVM's work in eight parts,** each a process of its own. | LLVM's share of a Debug build 8.7 to 1.7 GB (measured: a Debug `crane` made so runs pages); the thread checker 27 to about 7 GB (estimated) | proved on Crane, to be built |
| 6 | **The code between V8 and Crane as tables** in place of a copy for each member ([#960](https://github.com/crane-casa/crane/issues/960)). | 15 to 25 % of every build on every system (estimated) | to do |
| 7 | **Unchanged parts are not compiled again,** if the measurements after step 5 ask for it. | One changed line on arm64 Linux 152 to about 85 seconds (estimated) | later |
| 8 | **The release's last optimization over the parts,** each a process of its own. | The release from 31 to 52 GB down to under 12 (estimated) | later, only at equal speed |

**What it reaches.**

- **Memory:** every Debug build and every test program is under 12 GB after step 5, most of them under 7. The release, and the web tests' runner that is built like it, follow with step 8. Until that is proved as fast, they keep today's way: 17 to 26 GB without debug information, 31 to 52 GB with it.
- **Half of the instructions, one changed line:** reached on every system with step 2, or close to it, and passed with step 5 or 6.
- **Half, Debug from nothing:** reached where LLVM makes the code. On x86-64 Linux, where Zig makes it, the C libraries alone are more than half of the build, so it is not reached unless they are fetched ready made.
- **Half, a release from nothing:** just reached for the release that our machines make (11.1 of an allowed 11.2 trillion, estimated: a margin of one percent). **Not reached for the one that ships:** 15 trillion if a release may lose some of its forced inlining, 19.6 if not.

**What only the user can decide:**

1. **C libraries fetched ready made,** as V8 is now, in place of compiling curl, BoringSSL, SQLite and the rest in every build from nothing. They are 1.9 trillion of every cold build. It is the only way found to halve a cold Debug build on x86-64 Linux.
2. **Which cold release the half is meant of:** the one that ships, or the one that our machines make all day.
3. **One corrected line in the compiler.** It would take most of 6.6 trillion instructions out of the shipped release without a change of the program. Today's rule is the compiler as published, and nothing in this design needs it.
4. **Rarely used code at a lower optimization.** Not recommended: "rarely used" is judged by web pages, and DevTools, which agents drive, would be in it.

## The parts and their edges

```text
 Zig sources ──► analysis of one program (Zig, 2.6 GB)
                   │  one file of raw LLVM code
                   ▼
                 splitter ──► 8 parts ──► LLVM, one process for each, under the budget
                   │                         │ Debug: object files
                 checker (shares no code     │ release: code for the thin link, with the counted profile
                 with the splitter)          ▼
                                           link ◄── V8, C libraries, the wrapper
 the engine's adapter, its callbacks cut at their first line ──► small generator ──► snapshot, one file for tests,
                                                                                      products and libcrane.a
```

- **One analysis for each program.** Its edges stay those that the project has: the engine and platform protocols, and each impl behind its own generated file. Nothing about them changes.
- **The raw file.** The published compiler writes it with `-fllvm -fno-libllvm -fno-emit-bin --verbose-llvm-bc=<file>`. It holds the whole program before any of LLVM's passes.
- **A part** holds all of the file's tables unchanged and the bodies of its own functions, bit for bit. What other parts call is given a hidden name that no library has. A function goes to a part by the namespace that declares it, after a small table that changes only by review.
- **The checker** reads the file and the parts with the reader of Zig's own library and compares them: every table the same, every body in exactly one part, every body the one of that function. LLVM checks each part again, and the linker each name.
- **The snapshot's callbacks** are the 40 that its templates name, registered by name. The snapshot's stamp has a digest of the names in their order, so a program refuses a snapshot that was made against others.
- **x86-64 Linux Debug** has no LLVM in it. Zig's own back end stays, and only steps 0, 2, 3 and 6 reach it.

## The steps

Each is an issue of its own under [#1453](https://github.com/crane-casa/crane/issues/1453), lands by itself, and carries its own measured saving. Sizes are lines of source with their tests, estimated.

### 0. A memory budget

- **What:** `max_rss` on each heavy step. A tool that watches the whole process tree of a build from its start to its end. A check in CI that fails at 12,000,000,000 bytes, or when a process was missed, and adds the figures to a history file.
- **Risk:** low. A limit that is too tight makes a build slower.
- **A mistake shows as:** a step that fails by name with its peak; a test starts two grandchildren at once and must see both.
- **Size:** 900 to 1,600.

### 1. Debug information only where it is read

- **What:** `-Dstrip-programs` for the programs that run Crane, beside `-Dstrip-tests`. Then the default of a person's Debug build where LLVM makes the code, with one flag for all of it. `libcrane.a` for a release and every crane made for a channel are refused with it.
- **Measured,** cold, `crane-release`:

  | | with | without |
  |---|---|---|
  | x86-64 Linux | 22,452 billion, 41 GB | 13,315 billion, 19 GB |
  | arm64 Linux | 20,627 billion, 52 GB | 13,027 billion, 26 GB |
  | macOS, arm64 | 21,297 billion, 31 GB | 14,059 billion, 17 GB |
  | x86-64 Linux, the web tests' runner after it | 16,313 billion, 36 GB | 7,877 billion, 17 GB |

  The test suites inside `src/` are reached too. Eleven of them have the whole engine in them; where LLVM makes the code each took 16 to 20 GB and 12 to 22 minutes, and takes 8 to 11 GB and one to two minutes now.
- **Risk:** a crash has addresses and no names. It is read by building the same commit with them.
- **What it is not:** the same program. On macOS and on arm64 Linux the release has 0.1 % less machine code without its debug information. The compiler builds other code when nobody will debug it, before LLVM sees any: a Debug `crane` for arm64 Linux has 5.2 million basic blocks with the information and 3.9 million without. So the instructions of what ships are counted with a program that has it, and the names of the one do not fit the addresses of the other.
- **Two ideas for the names,** neither planned: both programs keep their unwind tables, so a tool could pair their functions by order, length and code. Or the names of the functions alone could stay in a stripped program; the compiler has them in the file it gives to LLVM, and only marks them as private.
- **Size:** 350 to 800.

### 2. One small generator for the snapshot

- **What:** the generator is made from the same source as the browser, with one difference that is known when it is compiled: each of the 40 callbacks that the snapshot names ends at its first statement. So nothing that such a callback calls is in the program, and what is left is the engine's adapter, the wrapper and V8.
- **Why 40 are enough:** V8 looks into the table of an embedder's callbacks only for a callback that a snapshot holds. Crane gave it all 9,234, and to have their addresses the generator had to have the browser. The snapshot holds three templates (`EventTarget`, the named properties object, `Window`) with 40 callbacks.
- **Measured,** the generator after one changed line:

  | | instructions | memory | seconds |
  |---|---|---|---|
  | x86-64 Linux | 550 to 30 billion | 2.3 to 0.8 GB | 53 to 6 |
  | arm64 Linux | 1,002 to 33 billion | 9.4 to 0.5 GB | |
  | macOS, arm64 | 982 to 42 billion | 6.4 to 0.8 GB | 64 to 4 |

  A cold build also loses the C libraries' second set, which only the old generator linked.
- **Risk:** medium. A callback in another's place would be a silent fault, so the stamp has their names in their order: the stamp before covered groups of them and missed two that trade places.
- **A mistake shows as:** a program that refuses the snapshot; a callback that runs in the generator, which stops there and says which; a test that makes the snapshot once more from the test program's own templates and compares the two files byte for byte.
- **The plan before** was a generated list of every callback and an installer written by hand for the three templates. Neither is needed.
- **Size:** 900 lines, half of them tests and what they need.

### 3. Fewer inlined calls in a Debug build

- **What:** a function that is inline for its speed alone says `callconv(hot)`: inline in a release, plain in a Debug build. `invariant.assert` is one function in a Debug build and says the caller's place as before. `zig build check-inlined-calls` counts the inlined calls of a Debug `crane` from its debug information, against a number that only goes down.
- **Measured, all debug information kept:** arm64 Linux, analysis 8,978 to 1,391 billion instructions and 4.9 to 3.8 GB, LLVM 1,263 to 946 billion and 17.8 to 12.4 GB. x86-64 Linux, whole, 701 to 565 billion, and the program 2.6 to 1.7 GB.
- **Why it is so much:** the compiler's writer of debug information stores one record for each function and each inlined call in a table, all under the same hash: 830,000 of them, searched one after the other.
- **For a release:** two functions that are empty outside Debug make 33,900 of its 596,000 records and can go without a change of the machine code. More than that changes the shipped program's code and needs the proof of its speed.
- **Size:** 300 to 800.

### 4. Zig's analysis and LLVM apart

- **What:** the build runs the analysis to its raw file, lets the process end, and then runs LLVM on the file with the flags that Zig itself would give it.
- **Risk:** a flag that is not the same. The step compares its command with what the compiler prints for the ordinary build, and one whole program made both ways.
- **Costs:** 1 to 5 % more instructions.
- **Size:** 700 to 2,000.

### 5. Eight parts

- **What:** the splitter and the checker above. As many LLVM processes at once as fit the budget.
- **Measured on Crane's own file,** a Debug `crane` for arm64 Linux without debug information (200,521 functions, 154 MB), with a probe of 600 lines:

  | | instructions | memory | seconds |
  |---|---|---|---|
  | LLVM on the whole file | 644 billion | 8.7 GB | 62 |
  | splitting it into eight | 73 billion | 3.4 GB | 5 |
  | LLVM on one part | 93 to 96 billion | 1.5 to 1.7 GB | 9 to 10 |
  | all eight parts | 752 billion | | |
  | the link | 88 billion | 1.8 GB | 12 |

  The linked `crane` starts and runs pages with scripts, custom elements and URLs.
- **Costs:** each part carries the tables, 15 billion instructions and 0.5 GB for each, so eight parts are 17 % more of LLVM's work. In time it is less, because the parts run beside each other.
- **Risk:** a function that is lost or there twice, which the linker names; a call that goes to a wrong function of the same type, which only the checker sees. The tests plant such faults.
- **Size:** 2,200 to 3,600.

### 6. The bindings' glue

- **What:** #960. `world_members.zig` first, then the installers, then conversions. The direct members that are hot stay as they are.
- **Why here:** 34 % of the engine's code outside the tests is made from it. It is the only step after 2 and 3 that makes the x86-64 Debug build smaller.
- **Risk:** the hottest path of the shipped program. Each piece carries its web tests and its cost pair.
- **Size:** 2,000 to 5,000, in several issues.

### 7. Unchanged parts are not compiled again

- **When:** only if the measurements after step 5 say that it pays. Today one changed line would touch the tables of every part.
- **What:** smaller tables, names that do not depend on the order of analysis, a cache by the parts' exact bytes, and a checker that follows every operand back to the original.
- **Size:** 3,000 to 8,000.

### 8. The release over the parts

- **What:** each part gets its first optimization and the counted profile by itself. LLVM's thin link then decides from summaries what goes where, and each part is finished in a process of its own.
- **Ships only when** instructions and cycles of the whole performance suite are not worse on any of the four targets. If the thin link loses, the hot parts are joined into one that still fits. If that loses too, the release keeps today's way and its memory stays an open part of #1453.
- **Also here:** what ships keeps only names, lines and inlined frames. LLVM cuts the rest first, if the machine code is the same byte for byte and a crash still names its inlined frames.
- **Size:** 2,500 to 5,000.

### Later, one at a time

Pieces of Crane's source as separate units, a narrow edge first (one provider behind the platform protocol), each only for a measured saving. Nothing above waits for it.

## The ways that were rejected

| Way | Why not |
|---|---|
| Cut the core into separately compiled units first | The impls call 785 different functions of `dom`, `html` calls 445 of them, with types that no C interface carries. Months of work, private copies of state where the linker sees nothing, and the memory does not need it: the analysis is 2.6 GB. |
| Every program writes its own snapshot | A second link for each product, impossible for a library, and the second set of C libraries stays. |
| Fewer threads at the release's link | LLVM starts one for each part whatever it is told. With one part the link still holds 16 GB (macOS, without debug information). |
| Lines only as the default of a Debug build | Zig has written everything before LLVM can cut it. It would save an eighth. |
| 16 to 64 parts at once | Each carries the tables: 16 parts cost about 36 % more of LLVM's Debug work, 8 cost 17. |
| The glue before the parts | It leaves the thread checker, the library and the release above 12 GB for weeks, on the shipped program's hottest path. |
| Drop one of the release's two optimizations | Measured before: 1.7 to 2.6 % more instructions in the shipped program. |
| `-fincremental` | Tried on a build shortly before 0.17.1: its new linkers cannot take V8's archives, it keeps nothing from one `zig build` to the next, and LLVM writes the whole program again. |
| Another or a changed compiler, an outside build service | The user's decision; see above for the one line that would matter. |

## How it was found

Three researchers worked on the question apart from each other and then argued for four rounds until all three signed the same plan. They read how Chromium, Firefox and WebKit are built, and the published work on whole-program optimization, thin links, codegen units and build caches.

- **Chromium** ships ThinLTO with one process for each part and a limit on the links that run at once. This design takes both.
- **Firefox** joins C++ files to share the work of parsing. Crane's trouble is after the parsing.
- **WebKit** limits heavy jobs in its build files, as step 0 does.
- **Rust's codegen units** cut one analysis into parts for LLVM, as steps 4 and 5 do from outside the compiler.
