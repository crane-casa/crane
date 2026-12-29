# How Crane is compiled: the design

December 26, 2026, for [#1453](https://github.com/crane-casa/crane/issues/1453). Figures are of commit `2b527ac0d` with `-j2`, unless a line says otherwise. Work is counted in retired instructions of the build and all of its children; memory is what all processes of the build held at one moment, in GB of 1,000,000,000 bytes. "Measured" and "estimated" are said of every figure that matters.

## In three minutes

**The goal:** every documented build stays under 12 GB, needs at most half of today's instructions, and the shipped program stays as fast.

**What was wrong.** Zig compiles a program as one piece, so each of Crane's programs holds the whole browser in memory, and LLVM holds it a second time, larger. On x86-64 Linux a cold `crane-release` takes 22.5 trillion instructions and 44 GB. The analysis of Crane's code is not the trouble: it needs 2.6 GB. The trouble is what comes after it:

- LLVM gets the whole program at once and keeps it while it optimizes, and once more at the link, while eight threads write machine code.
- About half of a release's work goes into debug information, most of it before LLVM begins. One fault in the compiler's own library makes that time grow with the square of the number of inlined calls.
- The test loop compiles the browser twice: once for the tests, and once for a program that runs for a fifth of a second to write V8's start-up snapshot.

**What we do.** The programs stay as they are, one analysis for each. What follows the analysis is cut:

| # | Step | What it saves | State |
|---|---|---|---|
| 0 | **A memory budget.** Each heavy step says what it needs, the build runs only what fits, and a check fails at 12 GB and keeps the figures. | Two large compiles no longer stand side by side where there is no room for both | made |
| 1 | **Debug information only where somebody reads it.** None on our own machines, none by default where LLVM makes the code of a person's Debug build, all of it by one flag. What ships keeps names, lines and inlined frames. | Cold release on x86-64 Linux 22.5 to 13.3 trillion and 44 to 20 GB (measured) | made |
| 2 | **One small program for the snapshot,** the engine's adapter and V8 alone, in place of a second browser. | That program after one changed line: 550 to 30 billion instructions and 2.5 to 0.8 GB on x86-64 Linux, 1,002 to 33 billion and 10.0 to 0.5 GB on arm64 Linux, 982 to 42 billion and 6.8 to 0.8 GB on a Mac (measured) | made |
| 3 | **Fewer inlined calls in a Debug build:** 201 small functions are inlined for speed, which only a release needs. | A Debug build with all debug information on arm64 Linux: 10.2 to 2.3 trillion (measured) | made |
| 4 | **Zig's analysis and LLVM in two processes,** one after the other. | The larger of the two counts, no longer their sum | made with step 5 |
| 5 | **LLVM's work in four parts,** each a process of its own. | A Debug `crane` on arm64 Linux 11.0 to 4.9 GB, all processes together, and its largest process 2.8 GB; with debug information on macOS 12.2 to 6.5 GB (measured); a thread-checked test program on x86-64 Linux 14 to 8.7 GB (measured) | made for every Debug program with the browser in it |
| 6 | **The code between V8 and Crane as tables** in place of a copy for each member ([#960](https://github.com/crane-casa/crane/issues/960)). | 15 to 25 % of every build on every system (estimated) | to do |
| 7 | **Unchanged parts are not compiled again:** 64 parts, each with tables of its own. | A Debug `crane` after one changed function on arm64 Linux 79 to 57 seconds (measured) | made |
| 8 | **The release in steps, each a process of its own:** its analysis, LLVM's two optimizations of the whole, and the machine code in eight parts. | The release from 33 to 56 GB down to 11.5 on Linux and 6.9 on macOS (measured) | made |

**What it reaches.**

- **Memory:** every documented Debug build, and every build of the tests with `-j2`, stays under 12 GB (measured, the table below). So does a release: 11.5 GB on x86-64 Linux, 11.1 on arm64 Linux and 6.9 on macOS (measured). The library for arm64 Linux does not, 20.7 GB: one process of LLVM's makes it. The web tests' runner is built like a release, and was not measured.
- **Half of the instructions, one changed line:** reached on every system (measured).
- **Half, Debug from nothing:** reached on arm64 Linux and on macOS (measured). On x86-64 Linux the C libraries alone are more than half of the build, so it is not reached unless they are fetched ready made.
- **Half, a release from nothing:** reached on arm64 Linux and on macOS, 10.2 and 10.3 trillion (measured). On x86-64 Linux it takes 11.7 of an allowed 11.2: the C libraries again, and there NASM as well, which assembles the AV1 decoder ([#2042](https://github.com/crane-casa/crane/issues/2042)).

**What steps 0 to 5 reached,** Debug builds without debug information, December 26 and 27, 2026:

| Billion instructions, and memory of all processes together | x86-64 Linux: before | after | arm64 Linux: before | after | macOS, arm64: before | after |
|---|---|---|---|---|---|---|
| `crane` from nothing | 3,008, 6.9 GB | 2,860, 4.6 GB | 12,719, 22.6 GB | 2,453, 5.0 GB | 12,506, 18.0 GB | 3,114, 2.7 GB |
| `crane` after one changed function | 1,258, 5.5 GB | 601, 2.7 GB | 11,129, 22.6 GB | 611, 2.7 GB | 9,975, 18.0 GB | 673, 2.6 GB |
| the tests of `html` after one changed function | 4,697, 12.0 GB (`-j4`) | 1,699, 10.8 GB (`-j4`) | 19,110, 29.9 GB (`-j4`) | 1,624, 6.4 GB | 18,339, 18.0 GB | 1,685, 3.4 GB |
| `crane-check` after one changed line | 1,407, 4.0 GB | 339, 2.0 GB | 1,813, 10.3 GB | 332, 1.9 GB | 1,863, 6.9 GB | 371, 1.9 GB |
| every test program from nothing | 22,248, 12.2 GB (`-j4`) | 33,025, 11.7 GB (`-j4`) | 45,485, 35.0 GB (`-j4`) | 31,507, 8.2 GB | 45,937, 18.1 GB | 32,921, 5.4 GB |

On x86-64 Linux a Debug build keeps its debug information by default, and the compiler's own back end makes it: `crane` takes 2,189 billion instructions and 4.9 GB from nothing, and 534 billion instructions and 4.9 GB after one changed function. Every test program from nothing is the one row that went up. Without debug information LLVM makes those programs there now, because the other back end can take a wrong branch in them ("The parts and their edges", below).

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
                 splitter ──► 64 parts ─► LLVM, one process for each, under the budget
                   │                         │ Debug: object files
                 checker (shares no code     │ release: code for the thin link, with the counted profile
                 with the splitter)          ▼
                                           link ◄── V8, C libraries, the wrapper
 the engine's adapter, its callbacks cut at their first line ──► small generator ──► snapshot, one file for tests,
                                                                                      products and libcrane.a
```

- **One analysis for each program.** Its edges stay those that the project has: the engine and platform protocols, and each impl behind its own generated file. Nothing about them changes.
- **The raw file.** The published compiler writes it with `-fllvm -fno-libllvm -fno-emit-bin --verbose-llvm-bc=<file>`. It holds the whole program before any of LLVM's passes.
- **A part** has the bodies of its own functions and tables of its own, with the entries that these need (step 7). What other parts call is given a hidden name that no library has. A function goes to the part that a hash of its surroundings' name says, so nothing has to be looked after, and one function more moves no other.
- **The checker** shares no code with the splitter but the reader of single records. It puts the file's numbers in the place of each part's own and compares record for record: every entry of a table the one that it is said to be, every body in exactly one part, every body the one of that function. LLVM checks each part again, and the linker each name.
- **The snapshot's callbacks** are the 40 that its templates name, registered by name. The snapshot's stamp has a digest of the names in their order, so a program refuses a snapshot that was made against others.
- **x86-64 Linux Debug** with its debug information has no LLVM in it: Zig's own back end makes the code, and only steps 0, 2, 3 and 6 reach it. Without debug information LLVM makes it in four parts there too, because in such a program that back end can take the wrong branch after a comparison of two floats ([#1861](https://github.com/crane-casa/crane/issues/1861)). It is dearer than that back end: from nothing 1.4 times the work for a `crane`, and 2.2 times for the tests of `html` after one changed function.

## The steps

Each is an issue of its own under [#1453](https://github.com/crane-casa/crane/issues/1453), lands by itself, and carries its own measured saving. Sizes are lines of source with their tests, estimated.

### 0. A memory budget

- **What:** `max_rss` on each heavy step (`claimMemory` in `build.zig`). A tool that watches the whole process tree of a build from its start to its end (`tools/build_cost.zig`). It fails at 12,000,000,000 bytes, when the build holds a tenth more than in its last record, or when a process was missed.
- **The figures** are in [`compile-figures.jsonl`](compile-figures.jsonl), one line for each build: its commit, system and `-j`, its instructions and cycles, the most that all of its processes held at one moment, and its largest process. The first lines are of `2b527ac0d`, before any of the steps here.
- **Risk:** low. A limit that is too tight makes a build slower.
- **A mistake shows as:** a step that fails by name with its peak; a test starts two grandchildren at once and must see both.
- **Size:** 900 to 1,600.

### 1. Debug information only where it is read

- **What:** `-Dstrip-programs` for the programs that run Crane, beside `-Dstrip-tests`. Then the default of a person's Debug build where LLVM makes the code, with one flag for all of it. `libcrane.a` for a release and every crane made for a channel are refused with it.
- **Measured,** cold, `crane-release`:

  | | with | without |
  |---|---|---|
  | x86-64 Linux | 22,452 billion, 44 GB | 13,315 billion, 20 GB |
  | arm64 Linux | 20,627 billion, 56 GB | 13,027 billion, 28 GB |
  | macOS, arm64 | 21,297 billion, 33 GB | 14,059 billion, 18 GB |
  | x86-64 Linux, the web tests' runner after it | 16,313 billion, 39 GB | 7,877 billion, 18 GB |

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
  | x86-64 Linux | 550 to 30 billion | 2.5 to 0.8 GB | 53 to 6 |
  | arm64 Linux | 1,002 to 33 billion | 10.0 to 0.5 GB | |
  | macOS, arm64 | 982 to 42 billion | 6.8 to 0.8 GB | 64 to 4 |

  A cold build also loses the C libraries' second set, which only the old generator linked.
- **Risk:** medium. A callback in another's place would be a silent fault, so the stamp has their names in their order: the stamp before covered groups of them and missed two that trade places.
- **A mistake shows as:** a program that refuses the snapshot; a callback that runs in the generator, which stops there and says which; a test that makes the snapshot once more from the test program's own templates and compares the two files byte for byte.
- **The plan before** was a generated list of every callback and an installer written by hand for the three templates. Neither is needed.
- **Size:** 900 lines, half of them tests and what they need.

### 3. Fewer inlined calls in a Debug build

- **What:** a function that is inline for its speed alone says `callconv(hot)`: inline in a release, plain in a Debug build. `invariant.assert` is one function in a Debug build and says the caller's place as before. `zig build check-inlined-calls` counts the inlined calls of a Debug `crane` from its debug information, against a number that only goes down.
- **Measured, all debug information kept:** arm64 Linux, analysis 8,978 to 1,391 billion instructions and 4.9 to 3.8 GB, LLVM 1,263 to 946 billion and 17.8 to 12.4 GB. x86-64 Linux, whole, 701 to 565 billion, and the program 2.6 to 1.7 GB.
- **Why it is so much:** the compiler's writer of debug information stores one record for each function and each inlined call in a table, all under the same hash: 830,000 of them, searched one after the other.
- **For a release** the copies are LLVM's to make. The compiler takes these functions as plain ones there too, and LLVM is told their names (`tools/llvm_parts/copied.zig`), so the compiler's own work falls from 6,041 to 1,634 billion instructions on arm64 Linux. Left to LLVM's own judgement they cost speed: the performance suite did 5 % more instructions, and reading `node.nodeType` 57 % more.
- **Size:** 300 to 800.

### 4. Zig's analysis and LLVM apart

- **What:** the build runs the analysis to its raw file (`tools/llvm_parts`), lets the process end, and then runs LLVM on the file with the flags that Zig itself would give it. The program's own build step is the link of what LLVM made, so everything that asks for the program finds it where it was.
- **Which programs:** every Debug `crane`, `crane-lib` and `crane-webdriver`, and every test program with the browser in it, where LLVM makes the code: on every system but x86-64 Linux, and there without debug information or with the thread checker. The check also names every such program or library that is still made whole.
- **Risk:** a flag that is not the same. `zig build check-llvm-parts`, one of the lints, compiles one object both ways and asks for the same bytes; and it makes a small program whole, in one part and in four, which must print the same.
- **Found on the way:** a program has 1,400 modules with 130,000 imports. As arguments of a build step they made the build's own configuration 67 MB, from 1.6. The tool reads them from two files, one of which most programs share: 2.9 MB.

### 5. Four parts

- **What:** the splitter and the checker above. As many LLVM processes at once as fit the budget.
- **Measured,** a Debug `crane` without debug information, `-j2`, its C libraries made before:

  | arm64 Linux | instructions | memory | seconds |
  |---|---|---|---|
  | as one piece | 1,008 billion | 11.0 GB | 99 |
  | in four parts, 48 billion of it for the tool itself | 1,175 billion | 4.9 GB, two processes beside each other | 116 |
  | of that, the analysis | 359 billion | 2.6 GB | 49 |
  | splitting and comparing | 28 billion | 0.5 GB | 4 |
  | each part | 137 to 158 billion | 2.4 to 2.8 GB | 21 |
  | the link | 27 billion | 1.5 GB | 2 |
  | after a change that leaves the program as it was | 466 billion | 2.7 GB | 62 |

- **Why four and not eight, then:** each part carried the tables of the whole file. Eight parts were 17 % more of LLVM's work and four 9, and with four LLVM already held no more than the analysis does. With step 7 there are 64.
- **An object is kept** under a name made of its part's bytes, the arguments and the compiler, for a week. A change that leaves the program as it was - a comment, a test, a function that this program does not have - costs its analysis alone. A change inside one function that needs nothing new of the tables leaves three of the four objects as they were.
- **For that the names must not change with every build.** The compiler puts a number of its own into the names of generic functions, types and constants, and some of those numbers depend on which of its threads was first. Private names have a count of their own in the parts: the third `mem.eql` is the third whatever else the program has.
- **Risk:** a function that is lost or there twice, which the linker names; a call that goes to a wrong function of the same type, which only the checker sees. The tests plant such faults, and what the splitter does not know it refuses.
- **What the first run of every suite found:** a linker of ELF files ends a name at `@@`, where a symbol's version begins. Two functions whose names were the same up to there became one, without a word, and three tests of 27,000 called themselves. A name that the split makes visible has a `#` for each `@` now, no two may be the same, the checker compares them, and the small program of `check-llvm-parts` has two such functions. After the link every function of the parts is looked for in the program.
- **With debug information** each part has that of its own functions, and of the types that they use. A cold `crane` on macOS holds 6.5 GB with two parts beside each other, and 3.9 with one after the other, in place of 12.2. It is 6 % more work than in one piece.
- **With the thread checker** its reports must stay what they were. A race, and two locks that two threads take in either order, are planted in a small program so that their two sides lie in two parts. `check-llvm-parts` compares what the checker says of the program made whole and of the one in four parts, stacks and all.
- **Size:** 3,060 lines, a seventh of them tests.

### 6. The bindings' glue

- **What:** #960. `world_members.zig` first, then the installers, then conversions. The direct members that are hot stay as they are.
- **Why here:** 34 % of the engine's code outside the tests is made from it. It is the only step after 2 and 3 that makes the x86-64 Debug build smaller.
- **Risk:** the hottest path of the shipped program. Each piece carries its web tests and its cost pair.
- **Size:** 2,000 to 5,000, in several issues.

### 7. Unchanged parts are not compiled again

- **What** ([#1936](https://github.com/crane-casa/crane/issues/1936)): 64 parts in place of four, each with tables of its own. LLVM's work does not grow with their number any more: 687 billion instructions for the tests of `html` in four parts, 692 in 32 (arm64 Linux). The largest process of LLVM's holds 0.7 GB in place of 3.3.
- **A part says nothing of the rest of the program,** so its bytes are the same as long as nothing of its own changes:
  - its numbers count its own entries, in the order in which its functions ask for them;
  - a number that the compiler put into a name is made of what it stands for: of a function's code, of a constant's value, of the place of a structure among those of its name;
  - a field that the compiler makes as wide as the file's table is long is written as wide as its number;
  - the path of V8's startup data, which has a hash of the data in it, is no constant of a test program any more. The link says it (`src/runtime/engine_startup_of_tests.zig`).
- **What LLVM would get twice it gets once:** of the 271,662 functions of the tests of `html` 21,382 are the code of another one, made for another type of the same form, and 24,000 of its 265,000 variables are constants that say the same. The compiler says of each whether its address means something, and a function is one with another only where nothing but calls names it.
- **Measured,** arm64 Linux, without debug information, `-j2`:

  | | four parts | 64 parts |
  |---|---|---|
  | `crane` after one changed function | 611 billion, 2.7 GB, 79 seconds | 527 billion, 2.7 GB, 57 seconds |
  | `crane` from nothing | 2,453 billion, 5.0 GB, 188 seconds | 2,468 billion, 3.2 GB, 162 seconds |

  Of the 527 billion the compiler's own work is 359, and LLVM's is 6.
- **What it does not do:** the 17 test programs with the browser in them have most of its code in common, function by function (62 % of the tests of `html` and 74 % of those of `dom`, by weight), but not part by part. LLVM still makes it 17 times. Two things stand in the way beside the parts: which functions a program has follows from what its tests ask for, and the compiler numbers the errors of each program anew.
- **Size:** 2,500 lines, two fifths of them tests.

### 8. The release over the parts

- **What:** each part gets its first optimization and the counted profile by itself. LLVM's thin link then decides from summaries what goes where, and each part is finished in a process of its own.
- **Ships only when** instructions and cycles of the whole performance suite are not worse on any of the four targets.
- **Made of it** by December 29, 2026 ([#2038](https://github.com/crane-casa/crane/issues/2038), [#2039](https://github.com/crane-casa/crane/issues/2039)):
  - Zig's analysis and LLVM's first optimization are two processes, and LLVM copies the small hot functions, not the compiler.
  - LLVM gets no types and no variables of a release. What ships has names, lines and copied calls, which is all that a crash report asks for.
  - LLVM's second optimization ends with its own code of the program in a file, and the machine code is made of that in eight parts, by processes of their own. On Linux the parts are those that the linker made for its threads. For macOS the linker made one, and the tool that divides the program knows what a Mach-O link cannot say ([building.md](../building.md#a-release-in-five-steps)).
- **Tried and left out,** with what it showed:
  - *LLVM's first optimization in 16 parts.* Cut by namespace it cost speed. What repaired it: all that runs in one part, by a list from the counted profile; the value of each constant in every part that names it; and a variable that changes in one part with everything that touches it. Then the 402 rows of the suite took 1.0015 times the instructions, the middle row 1.0001 times. But some rows stayed over 3 %: those of the canvas, up to 7 %, whose code no recorded page runs, and at least four others whose cause was not found. And it saved about 6 % of the work of a release.
  - *Parts that are kept from one build to the next* ([#2201](https://github.com/crane-casa/crane/issues/2201)). A change that moves no line left all 16 parts of the machine code as they were. One that adds a line made all of them anew: it moves the lines of the rest of its file, and functions of that file are copied everywhere.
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
