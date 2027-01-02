# Releasing Crane

How to cut a Crane release - the first, 0.1.0, and every one after it - and what is decided about the published binaries. A release is the nightly's pipeline on the release channel (the user, 2026-12-15 3:29 AM ET): the same tool, [`tools/release/main.zig`](../tools/release/main.zig) (`crane_release`, its file comment says what each command does), the same targets, checks, symbols and notes, published as a GitHub release and installed by the [installer](../install). Main runs the release; a lane prepares it.

Times are US Eastern. `<sha>` is the release commit's full 40-digit SHA, `X.Y.Z` the version (`0.1.0`), `X.Y` its minor line (`0.1`).

## The release, step by step

Each step is a command of the release tool, on the Linux release host ([the tool](#the-tool)); what the steps look at and write is in [`tools/release/steps.zig`](../tools/release/steps.zig), and nothing of it is written down a second time here (GitHub #1506).

```bash
"$T" steps vX.Y.Z --commit=$SHA              # where every step stands; reads only
"$T" step <name> vX.Y.Z --commit=$SHA        # what this step would write
"$T" step <name> vX.Y.Z --commit=$SHA --go   # does it
```

1. `step green` ([Preconditions](#preconditions)): the commit is one of main's or the head of the version's own branch ([Branches and tags](#branches-and-tags)), its tests are green, no issue of the version is open, build.zig.zon says the version, CHANGELOG.md has its section, and the counted profile is of this code.
2. `step forks` ([Dependencies](#dependencies-and-their-tags)): every fork that the build or the tests pin has the tag `crane-X.Y.Z`.
3. `step mirror`: every package of the build is kept as `deps-vX.Y.Z`.
4. `step hosts`: the frozen releases of V8 and of the toolchain are there, both hosts have the published V8, and the Mac can sign.
5. `step rehearsal` ([Building and publishing](#building-and-publishing)): the whole release, built, signed and checked, and nothing published: 56 minutes from nothing ([what runs at the same time](#what-runs-at-the-same-time)), 5 out of the caches (0.2.0).
6. `step numbers` ([README, CHANGELOG and crane-www](#readme-changelog-and-crane-www)): the pages have the numbers that were measured of this code, and nothing is left to fill in.
7. `step tag` ([Branches and tags](#branches-and-tags)): the branch `X.Y` and the tag `vX.Y.Z`. The version is public.
8. `step release`: built, signed, checked and published, in 7 minutes out of the rehearsal's caches.
9. `step check` ([Verifying a release](#verifying-a-release)): what was published installs and runs where nothing of Crane was before.
10. `step after` ([After the release](#after-the-release)): the milestone is closed and the branch protected.

- **A step looks before it does anything**, at GitHub and the hosts, and does only what is missing. So one that stopped is started again, at any point, and nothing that is published is ever replaced.
- **A step is refused until all before it have left their proofs** for the same commit (`~/crane-release-assets/release/vX.Y.Z/<step>.proof` on the host). The proofs of the first five count for a later commit as well when nothing but documents differs (merge_gate's rule, [`tools/docs_paths.zig`](../tools/docs_paths.zig)), and the line of build.zig.zon that says the version. **The commit to be tagged is on the branch before the rehearsal all the same:** every program carries its commit's hash, so a commit after it, of documents alone, has the release built anew.
- **It writes only with `--go`.** `tag` and `release` make the version public. Whether a version goes out is the user's decision, for that version and that commit, on that day: these two say what becomes public and want the commit repeated, `--go=$SHA`.
- **What GitHub does not answer is "cannot tell"**, which is never done. An open issue of the version is a refusal, and there is no option to go on: each one is closed, or has another milestone, before.

By hand, before and after: the release's own counted profile, the measurements and the pages ([Preconditions](#preconditions)), a new Mac account ([Verifying a release](#verifying-a-release)), the website, and main's next version.

[Patch releases](#patch-releases) and [rolling back](#rolling-back) follow.

## Preconditions

- **The page hunt ends clean on the checked build of `<sha>`** (tools/page_hunt.zig): on a Linux host, `zig build crane page-hunt -j2` - a Debug crane, which fills freed memory and checks its own rules -, then `./zig-out/bin/page_hunt --crane=./zig-out/bin/crane --out=tmp/page-hunt --runs=360 --jobs=6 --seed=<the date, as 20261226>`. What one run in a hundred meets, 360 runs meet 97 times of 100. Start it the day before: 0.2.0 waited two hours for what it found that morning. Nine pages whose handlers do again what they have just heard of are opened, and left in nine ways: tabs closed at work, ten at once, contexts thrown away, the browser ended. `tmp/page-hunt/report.txt` has each cause once, and how to have it again. A cause without an issue gets one before the tag; one that a release build has too holds the release up.
<<<<<<< HEAD
- **The number hunt ends clean on the release crane of `<sha>`** (tools/number_hunt.zig): `zig build number-hunt -j2`, then `./zig-out/bin/number_hunt --crane=<the release crane> --out=tmp/number-hunt --cases=tools/number_hunt/drawn.txt --jobs=8`, on x86-64 and on arm64 Linux. It gives every call and attribute of the IDL, every content attribute and every style 32 extreme numbers, and ends with 1 where a crane ended or stood still. Its report names the interfaces that it did not ask. Then the same with `--sets=worker,worker_steps,shared,shared_steps,service,service_steps,client,webdriver,mcp --webdriver=<the crane-webdriver of crane-webdriver-release> --limit=60` and without `--cases`: the workers, and what a client of the DevTools protocol, of WebDriver or of the MCP server sends.
- **The answer hunt ends clean on the release crane of `<sha>`** (tools/answer_hunt.zig): `zig build answer-hunt -j2`, then `./zig-out/bin/answer_hunt --crane=<the release crane> --out=tmp/answer-hunt --changes=200 --seed=<the date, as 20270127> --jobs=8`, on Linux, where the memory is looked at too. It is the server: each place where an answer can say a number, a length or a list has 41 extreme values, and the web tests' pictures, fonts, sounds, tracks and compressed bodies come damaged. `tmp/answer-hunt/report.txt` has what did not come back and how to ask it again; an end, a hang or too much memory holds the release up. What it does not ask (HTTP/2, a page's own process, a client that looks on) stands at its head.
||||||| c701f89ca
- **The number hunt ends clean on the release crane of `<sha>`** (tools/number_hunt.zig): `zig build number-hunt -j2`, then `./zig-out/bin/number_hunt --crane=<the release crane> --out=tmp/number-hunt --cases=tools/number_hunt/drawn.txt --jobs=8`, on x86-64 and on arm64 Linux. It gives every call and attribute of the IDL, every content attribute and every style 32 extreme numbers, and ends with 1 where a crane ended or stood still. Its report names the interfaces that it did not ask. Then the same with `--sets=worker,worker_steps,shared,shared_steps,service,service_steps,client,webdriver,mcp --webdriver=<the crane-webdriver of crane-webdriver-release> --limit=60` and without `--cases`: the workers, and what a client of the DevTools protocol, of WebDriver or of the MCP server sends.
=======
- **The number hunt ends clean on the release crane of `<sha>`** (tools/number_hunt.zig): `zig build number-hunt -j2`, then `./zig-out/bin/number_hunt --crane=<the release crane> --out=tmp/number-hunt --cases=tools/number_hunt/drawn.txt --jobs=8`, on x86-64 and on arm64 Linux. It gives every call and attribute of the IDL, every content attribute and every style 32 extreme numbers, and ends with 1 where a crane ended or stood still. Its report names the interfaces that it did not ask. Then the same with `--sets=worker,worker_steps,shared,shared_steps,service,service_steps,client,webdriver,mcp --webdriver=<the crane-webdriver of crane-webdriver-release> --limit=60` and without `--cases`: the workers, and what a client of the DevTools protocol, of WebDriver or of the MCP server sends. And once with `--pairs=1 --sets=calls,worker --cases=tools/number_hunt/drawn.txt`: two numbers at once, two minutes.
>>>>>>> main
- **The refused keys are Chromium's newest** ([how](#the-refused-keys)).
- **A million damaged pictures of each format** have ended nothing at `<sha>` ([how](#damaged-pictures)).
- **What follows another project has been read** by somebody who wrote none of it, and each piece has its notice or is written anew ([how](#what-follows-another-project)).
- **What is open against each library has been read** since the last release, and nothing in it that a page can reach is left as it is ([the lists](#what-is-open-against-each-library)).
- **V8 is the newest of its branch:** `crane_release engine-age` says so ([Which V8, and how old](#which-v8-and-how-old)).
- **Random pages stand where the browsers that agree have them** (GitHub #1540): `zig build random-pages -j2`, then for each `--parts` of 1 to 5 `random_pages --chrome=<binary> --firefox=<binary> --safari=<program> --crane=<the release crane> --font=tests/wpt/fonts/Ahem.ttf --out=<dir> --cases=5000 --seed=<n>`, some seconds each. It ends with 1 where Chrome, Firefox and Safari agree on the boxes of a page and Crane has others, and its report has the smallest page of each kind: each of those has its issue before the release. (`--safari` names a program that shows the page whose path it is given in the WebKit of a Mac, and prints the text of `#said`: the head of tools/random_pages.zig. Without it the check is of the other two alone, and the release notes say so.)
- **No issue of the milestone `X.Y` is open** (`step green`).
- **Main is green at `<sha>`:** its Test Suite on GitHub (`step green`; a run of an earlier commit of the release's own counts when documents alone differ, or the version's line of build.zig.zon; for a branch `gh workflow run "Test Suite" --ref X.Y` starts it, and 0.2.0's took 1 h 36 min), its merge's gates (`merge_gate` for the last merge), and the release smoke (`zig build crane-release -j2 -Dcpu=apple_m1`, then `crane --dump-dom 'data:text/html,<body><script>document.body.textContent=6*7</script>'` prints exactly `<html><head></head><body>42</body></html>`; AGENTS.md "The release crane runs before every merge").
- **Code freeze:** once the last change for the release has merged, the release's own counted profile is recorded on that commit ([The counted profile](#the-counted-profile); 25 minutes on the pool, and an hour of gates for the commit). One commit pins it, gives build.zig.zon the version `X.Y.Z`, and brings the pages of the release, with placeholders for the numbers in README.md alone (the suite `release` refuses one in CHANGELOG.md). The profile decides how fast the program is, so nothing is measured before it.
- **Then the release numbers, always measured at the release's own code** (the user, 2026-12-15 5:10 AM ET), never an earlier generation's or round's: that commit is now the head of main, or of the branch `X.Y` where main has gone on. GitHub's Test Suite and a fresh WPT generation (`zig build wpt-progress -j2`, `gh-pages` pushed) come first, side by side. One last commit of documents alone has the generation's numbers in README.md, CHANGELOG.md and crane-www. It goes to the branch at once, all the steps are done at it, and it is the one tagged. While GitHub's run goes on, a performance round is measured on linux-1, its page published, and on linux-2 the signed run is made by hand at that last commit (`crane_release release vX.Y.Z --commit=$SHA --dry-run`: what `step rehearsal` does, which waits for the run). WPT subtests are the WPT files' alone: Crane's own tests (`tests/wpt/crane/`) are reported apart and never added to them.
- **The list of public suffixes was made anew** before the freeze ([The list of public suffixes](#the-list-of-public-suffixes)); the nightly's log says how old it is.

## Versions

**Semantic versioning is for now only** (the user, 2026-12-16 10:12 AM ET: "when we get closer to 1.0 or for 1.0 we're going to abandon the semantic versioning of Crane. Being a browser that should remain backwards compatible 'forever' means that we cannot really follow semver. For now semver is fine"). A browser keeps old pages working indefinitely, so a "breaking change" major version does not fit it. The scheme that replaces semver is decided near or at 1.0; until then, versions stay `X.Y.Z`.

`build.zig.zon`'s `.version` is Crane's version, written nowhere else (the user, 2026-12-15 3:37 AM ET: "there should be one version string in build.zig.zon and it should be used everywhere that needs a version number"). build.zig reads it (`package_version`) and hands it on; `zig build lint-version-literals` (part of `zig build test`; [`tools/lint_version_literals.zig`](../tools/lint_version_literals.zig)) fails when the version - `X.Y.Z`, or the user agent's `Crane/X.Y` - is written as a literal anywhere in build.zig, the installer, `src/`, `tools/`, `tests/` or `include/`, except a line [`tools/version_literals_allowlist.txt`](../tools/version_literals_allowlist.txt) lists as another program's version. **A version bump is one edit, to build.zig.zon; the lint proves nothing else needs changing.**

| What states it | Where | A release reads | A nightly reads |
| :--- | :--- | :--- | :--- |
| `--version`, the startup banner, crash log and crash report | `-Dcrane-version` (default: the zon's), [`tools/crane_channel.zig`](../tools/crane_channel.zig) | `crane 0.1.0 (<sha9>)` | `crane-nightly 2026-12-15 (<sha9>)` |
| CDP `Browser.getVersion` product, `/json/version` Browser | [`src/devtools/server.zig`](../src/devtools/server.zig) | `Crane/0.1.0`, revision `@<sha>` | the same (the zon's version) |
| The user agent's product token; UA-CH brand and full version | [`src/fetch/internal/user_agent.zig`](../src/fetch/internal/user_agent.zig) | `Crane/0.1`; `0`, `0.1.0` | the same |
| MCP `serverInfo.version`; WebDriver `browserVersion` | `src/devtools/mcp/server.zig`, `src/webdriver/protocol.zig` | `0.1.0` | the same |
| libcrane `crane_version()` (`include/crane.h`) | [`src/lib_exports.zig`](../src/lib_exports.zig) | `0.1.0` | the same |
| WPT reports' `browser_version` | `tests/wpt_runner/wpt_test_ids.zig` | `0.1.0+<sha9>` | (runs on main: the zon's) |
| `crane.pc` `Version:` | the installer | `0.1.0` | `2026.12.15` |

The channel is chosen when the binary is built (`-Dchannel=release|nightly`, [Channels](#channels)): a nightly keeps its identity - its binary name `crane-nightly`, its date as its `--version`, its profile directory - and states the zon's version everywhere else. The release tool stamps a release with its tag's version and refuses a tag whose version is not the zon's (`targets.releaseVersion`), so a release can only publish the tree that says it is that version.

Between releases main's version is the next one's pre-release ([After the release](#after-the-release)), and nightlies state it. The branch `X.Y` stays `X.Y.N`.

## Dependencies and their tags

A patch release must rebuild from tags alone, years later, after any third-party URL is gone. Every input a release build fetches or embeds, and how it is held:

| Dependency | Pinned as | Held for a patch release by |
| :--- | :--- | :--- |
| curl (Crane's fork) | build.zig.zon `git+https://github.com/crane-casa/curl#<commit>`, content hash (`e1dd47c73e11` since a request is written into its buffer by whole strings; `66004ae56e39` from GitHub #1984, which made connections ahead of their requests; `c2730e5bbf73` from GitHub #1681, which let a Browser say which connections it keeps; `4ca800708b1d` from GitHub #1669, which settled what becomes of a request whose connection ends; `15853ffdb35c` from GitHub #1633, which let an upload go on beside a request that waits on its connection; `f868d7bc94a0` from GitHub #1590, which backported the order in which a transfer ends in upstream curl; `033241cd4c3a` from GitHub #479, which fixed failed lookups in curl's DNS cache; `56d4348939b9` from GitHub #203, which backported upstream curl's busy-loop fix for paused transfers; `e3e1c4a9cfc9` from GitHub #230, which dropped the package's dead brotli dependency) | tag `crane-X.Y.Z` on crane-casa/curl (a branch can be force-pushed; a tag keeps the commit reachable) |
| The list of refused keys ([below](#the-refused-keys)) | [`cert_verify_proc_blocklist.inc`](../src/platform/kit/curl/boringssl/cert_verify_proc_blocklist.inc), Chromium's file at `c80ad2f090de` of its main branch, December 26, 2026 | the copy |
| nghttp2 (Crane's fork) | `git+https://github.com/crane-casa/nghttp2#<commit>` (`c62429a6f83c`) | tag `crane-X.Y.Z` on crane-casa/nghttp2 |
| BoringSSL | release asset of crane-casa/boringssl `source-5b83e5d1abf0`, content hash | that release (Crane's own mirror of googlesource's archive, GitHub #209); never re-uploaded |
| Brotli, libjpeg-turbo, libwebp, NanoSVG, Expat, Mbed TLS | `codeload.github.com` archives of upstream commits, content hashes | the `deps-vX.Y.Z` mirror (below) |
| SQLite | `www.sqlite.org/2026/sqlite-autoconf-3540100.tar.gz` | the mirror |
| dav1d, and NASM, which assembles its x86-64 code while Crane is built and is in no program that is shipped | the projects' release archives, `downloads.videolan.org/pub/videolan/dav1d/1.5.5/dav1d-1.5.5.tar.xz` and `www.nasm.us/pub/nasm/releasebuilds/2.16.03/nasm-2.16.03.tar.xz`, content hashes | the mirror |
| zlib (Chromium's, packaged by Crane) | `git+https://github.com/crane-casa/zlib#<commit>` (`9628bb5222ed`), content hash: Chromium's zlib at `2ca6c6d74020` | tag `crane-X.Y.Z` on crane-casa/zlib |
| curl's own packages - allyourcodebase's zlib, zstd, openssl, mbedtls and boringssl, and what those pull in (OpenSSL's source, nasm, patch, googletest) - which `--fetch=all` fetches though no build compiles one (Crane links its own zlib, BoringSSL and Mbed TLS) | curl's build.zig.zon | the mirror |
| The counted profile ([below](#the-counted-profile)) | release asset of [crane-casa/build-files](https://github.com/crane-casa/build-files), `counted-profile-13`, content hash; a build with `-Dcounted-profile=none -Drelease-parts=1` does without | that release, never replaced |
| V8 16.0.141.32 with ICU (Chrome 160) | `jsengines/v8/16.0.141.32-1` on each host, `~/crane-release-assets/v8/16.0.141.32-1/<target>-static` on the release hosts; built by [`scripts/build-v8.sh`](../scripts/build-v8.sh) from tag 16.0.141.32 (`01ea1430edb0`) with nothing in it changed ([Stock V8](building-v8.md#stock-v8)), depot_tools pinned at `c4cdaeebba9b` | crane-casa/crane release `v8-prebuilt-16.0.141.32-1`, frozen: `build-v8.yml` refuses to replace an asset, so a rebuild is a new number (the script's `V8_BUILD`), tag and directory |
| The profiles that V8's archives are compiled with (GitHub #51): V8's own of its builtins and Chrome's of the C++, below | names and SHA-256 in [`scripts/build-v8.sh`](../scripts/build-v8.sh); fetched from Google's public buckets by its `profile` step | not mirrored: counts that steer the compiler, of which no byte is in an archive, and which Crane does not pass on. The release hosts keep what they fetched; a file that Google has deleted ends the rebuilding of that archive, not its use |
| Mozilla's Public Suffix List ([below](#the-list-of-public-suffixes)) | [`src/url/public_suffix_data.zig`](../src/url/public_suffix_data.zig), with its version and its commit at the top | the file itself, which a build reads and fetches nothing for |
| Zig 0.17.1 | [`tools/zig_toolchain.zig`](../tools/zig_toolchain.zig), `~/crane-toolchains/zig-0.17.1` | crane-casa/crane release `toolchain-zig-0.17.1`: ziglang.org's four archives, unchanged, never replaced. (v0.1.0 and the nightlies before it build from `toolchain-zig-0.17.1-dev.77c319a0f0`, which stays) |
| test262, ECMA-262's own tests ([building-v8.md](building-v8.md)): only a build with `-Dtest262` fetches it | `git+https://github.com/tc39/test262#<commit>`, the revision that the linked V8's DEPS names, content hash | the mirror |
| WPT (Crane's fork, tests only) | the `tests/wpt` gitlink | tag `crane-X.Y.Z` on crane-casa/wpt |
| sentry-cli 3.8.2 | [`tools/release/sentry.zig`](../tools/release/sentry.zig) (URL and SHA-256) | its SHA-256; a missing release fails the upload, never the build |
| CI | `.github/actions/setup-zig-pinned`, `setup-v8-prebuilt` (the two releases above) | the frozen releases |
| crane-www | its own repository | tag `vX.Y.Z` at the commit that publishes the release page |

Every archive ships `LICENSE` and `THIRD_PARTY_NOTICES.md`, which holds the copyright lines and full license text of everything a release compiles in or links; [`tools/release/notices.zig`](../tools/release/notices.zig) lists it, and `tests/release/notices_test.zig` fails when a build.zig.zon package is in neither its linked nor its not-linked list, or an entry or a license text is missing. What V8's archives bundle is not listed by hand: the V8 build script's `licenses` step ([`scripts/build-v8.sh`](../scripts/build-v8.sh), its "LICENSES" header) writes `LICENSES.txt` beside the archives - each component, its version, its license and the full text of its license files, from d8's link and GN's graph of the archives' targets - and Crane commits it as [`tools/release/engine_licenses.txt`](../tools/release/engine_licenses.txt); the same test fails when a component it lists is claimed by no notices entry (`notices.zig`, an entry's `.v8`), when the entry does not state the component's version, or when the component's license files carry none of the entry's licenses (GitHub #493). The 15.7.112.43 manifest was written without a rebuild, from the published `v8-prebuilt-15.7.112.43` archives' `args.gn` and `d8-link-inputs.txt` and the V8 checkout (`LICENSE_ARGS`, `LICENSE_LINK_INPUTS`); a V8 update runs the step (`all` does), copies its `LICENSES.txt` to `tools/release/engine_licenses.txt`, and changes the notices until the test passes. A new dependency, or a Rust toolchain update that bundles a new component, updates both before it ships.

**The profiles of V8's archives** (2026-12-23, [ruling rel805-8]: V8 may be built with Chromium's published profiles, for every archive that ships). Chrome 160.0.8195.85 ships this very V8 commit, so each archive takes the file that `chrome/build/<target>.pgo.txt` names at that tag. A new V8 takes the files of the Chrome release that ships it.

| Archives | File | SHA-256 | From |
| :--- | :--- | :--- | :--- |
| all four | `x64.profile` (V8 16.0.141.32, `"x64 profile can be applied to arm64"`, V8's BUILD.gn) | `a55a5804b16cb27bc7038d015d0e3dd3049553736fa6d1434ff4b171824ab8b1` | `storage.googleapis.com/chromium-v8-builtins-pgo/by-version/16.0.141.32/` |
| linux-x86_64, linux-arm64 | `chrome-linux-8195-1797356977-0981fe8ff550cb41ebfdb661e2777198ab9fbc3d-3c49b03ce95ceddb0856328ee91bb1f56570bf18.profdata` | `3f5bfaec1be0bd24a6d5b3066271df5e906f863f445f013e57c97a1d4821c088` | `storage.googleapis.com/chromium-optimization-profiles/pgo_profiles/` |
| macos-arm64 | `chrome-mac-arm-8195-1797371826-be588732c5b80f2c4127d1178254a90a7ca275f2-f08fa7323631fe0c9d2ca5a0949c711da1f1debc.profdata` | `30830f5b7569afb46874e1c8474ba13559d2e177666ee8e9ec151054c496cc81` | the same |
| macos-x86_64 | `chrome-mac-8195-1797356977-88125139e4c48d79e778e8cfc27a080166109781-3c49b03ce95ceddb0856328ee91bb1f56570bf18.profdata` | `30fc7ed044786a90572b8b893e0ea403ea06593baa6134fffa4498b7c0aa6e1d` | the same |

The sums are of the files as they are served, unpacked. Google publishes the Linux profile a second time, in the source archive of each Chrome release (`publish_tarball.py` of chromium/tools/build fetches it in); the files themselves state no license.

Host packages the release hosts need (llvm-objcopy 21, qemu-user and Ubuntu's libc6-arm64-cross on Linux; Xcode's tools and Rosetta 2 on macOS) are in [Release host prerequisites](#release-host-prerequisites).

**The tags** (`step forks`): `crane-X.Y.Z`, a lightweight tag, at the commit that each pin names. Which repositories have one build.zig.zon says: every one of `crane-casa` that it takes by commit, and the web platform tests' by the `tests/wpt` gitlink. ECMA-262's own tests (`tc39/test262`) are of others and get none: no release is built from them, and the mirror keeps a copy. The step refuses any other package of others that is taken by a commit.

**The mirror** (`step mirror`): every package that a build of `<sha>` fetches, lazy ones included, from the network into an empty cache - the package directory is empty too - and as the cache holds it: one file for each package, `p/<hash>.tar.gz`, copied unchanged (GitHub #230). Each file gives back its own hash, and a second fetch finds all of them with the network cut, before anything is published. At 2026-12-25 they are 27 packages, 197 MB.

**The frozen releases** (`step hosts`): `v8-prebuilt-<version>` has a static archive for each target, `toolchain-zig-<version>` is there, and on both release hosts each `<target>-static` directory is what the published archive has, every file with its own sum. An asset of theirs is never replaced.

**Rebuilding from tags alone** (a patch release, after an upstream is gone): download the `deps-vX.Y.Z` assets (`gh release download deps-vX.Y.Z --repo crane-casa/crane`), check them (`sha256sum -c SHA256SUMS`) and copy them unchanged into the build's global cache (`mkdir -p "$ZIG_GLOBAL_CACHE_DIR/p" && cp *.tar.gz "$ZIG_GLOBAL_CACHE_DIR/p/"`). Never `zig fetch <asset>`: Zig 0.17 stores a local tarball one directory too deep, and the build then rejects every package it holds with a hash mismatch (the 0.1.0 mirror's proof, 2026-12-15: with the copied cache and the network cut by a dead proxy, every package resolved and the build configured). Then the forks resolve by their `crane-X.Y.Z` tags' commits, V8 from `v8-prebuilt-16.0.141.32-1` (`.github/actions/setup-v8-prebuilt`), Zig from `toolchain-zig-0.17.1` (`.github/actions/setup-zig-pinned`): nothing reaches a third-party host.

### The refused keys

Crane's verifier has a list of public keys that no certificate may have: of certificates that were misissued, and of private keys that others have (GitHub #1609). Every browser refuses such certificates, each by a list of its own:

- Chrome 160: 109 keys in the program, and more that it fetches (CRLSet).
- Firefox: 947 entries in the program, fetched anew while it runs (OneCRL, read in the source of 164 on December 26, 2026); 938 of them name one certificate each, nine a key.
- Safari: macOS's verifier, whose database the system fetches anew from Apple, every three hours at most (read in the source of Security 61901.120.67, `SecRevocationDb.c`; asked on macOS 27.3).

Crane has the 109 keys, from Chromium's source. A key holds for every certificate that carries it, also for one that is made tomorrow, and a file can be read, compared and shipped on every system. **It is read anew before each release and with each move of V8**, for a key that is added there is one that somebody could use today:

```bash
f=net/cert/cert_verify_proc_blocklist.inc; ours=src/platform/kit/curl/boringssl/${f##*/}
~/crane-bin/foreign_source chromium "$f" | cmp - <(tail -n +5 "$ours") && echo "Chromium's newest"   # (zig build foreign-source-exe; it says the commit)
```

Where the two differ, the new file takes the place of the old one from its fifth line on, and its commit and date go into the first four lines, into the table above and into THIRD_PARTY_NOTICES.md. What the browsers fetch while they run is longer, and Crane has none of it (#188).

### What follows another project

Crane is under the MIT licence, and may follow a file under BSD, MIT, Apache-2.0 or a licence of that kind, with its notice. One under the LGPL, MPL, GPL or AGPL, or without a licence, nobody opens (AGENTS.md, rule 6). The lints of a landing hold what a comment says of its source (`lint-foreign-files`, `lint-foreign-comments`, `lint-notices`; [tools/AGENTS.md](../tools/AGENTS.md)). A function that says nothing of it they do not see, so before each release somebody reads who wrote none of what is new since the last one (GitHub #2220). In this order, by what was found on December 29, 2026:

1. **The functions whose comments name a file of another project**, new since the last release: `git diff v<the last release> -- src tools | grep -E '^\+.*\.(cc|cpp|mm|rs|tq)\b'`. Sixteen of sixteen places had one.
2. **The functions that stand near one of theirs**: on a pool host, on main's word, `zig build near-functions -j2 -- v<the last release> <a directory that is not there yet> tmp/near-functions.txt`. It fetches the sources, some minutes and 8 GB, and deletes them. Two of sixteen; of the 7,022 functions that were new a day after 0.2.0 it names 191, nearly all for nothing.
3. **What was written in the days after a file was opened**: `tmp/foreign-sources/opened.tsv` of the main checkout, which `foreign_source` writes.

Each pair is read side by side, and whoever has read a closed file writes nothing of the piece that takes the place of ours. The release's issue has a line for each step: who read it, how many pairs, and what came of them.

### Which V8, and how old

A page needs nothing but its own script to reach V8, and a flaw there is public with the change that repairs it. So Crane links a V8 whose branch is still repaired, and does not stay long behind it (GitHub #1354):

- **The V8 of Chrome's extended stable milestone**, which is every fourth (156, 160, 164). Its branch is repaired for eight weeks, that of any other milestone for two or three. V8 16.0 is Chrome 160's. Crane moves on when the next one is out, and starts four weeks before.
- **At most 14 days behind a patch of its branch.** A repair that is out shows an attacker where the flaw was, and to build the archives again is a night's work. They are built from the newest patch, a new number of V8's own and so a new directory and release. A flaw that Chrome says is used against people is not left for 14 days either. A release of Crane always has the newest.

`crane_release engine-age` asks V8's log of the branch and Chrome's schedule and says where Crane stands. The nightly asks each night, writes the answer into its log and raises an ALERT when V8 is late by these rules (the limits: [`tools/release/engine_age.zig`](../tools/release/engine_age.zig)).

### What is open against each library

A library that Crane ships has a public list of what is wrong with it, and whoever wants to end a browser reads it. The newest version says nothing about that: NanoSVG's was pinned, and its list had stood for four months with a drawing in it that ended Crane (GitHub #1566). So **each list is read when a library is pinned or its pin moves, and all of them before each release**, from the day of the last look on: the open issues and pull requests, and the security page. Each finding gets one line in the issue that the release has for it: whether it touches us, and why not. What a page can reach is an issue of its own at once.

**Two lists know all the libraries**, and a flaw may stand in them alone: Brotli's CVE-2026-111497 was in the notes of a release and in no advisory of the project, and strangers used it for two months while Crane had it (GitHub #1595). They are asked for each library by its name, and the names come from [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md), not from memory:

- [CISA's list of flaws that are used](https://www.cisa.gov/known-exploited-vulnerabilities-catalog) (also [as JSON](https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json)). One in it that is in a version we ship waits for no batch and no release.
- [GitHub's advisories](https://github.com/advisories), of every project.

| Library | What is open | Security |
| :--- | :--- | :--- |
| V8, and what it bundles (ICU, zlib, Abseil, Highway) | [issues.chromium.org](https://issues.chromium.org/issues?q=status:open%20v8) | the V8 entries of [Chrome's release notes](https://chromereleases.googleblog.com/) since the pinned version; V8's `git log` names the bug of each, and so says which of them a version has |
| BoringSSL | [crbug.com/boringssl](https://crbug.com/boringssl) | [its advisories](https://boringssl.googlesource.com/boringssl/+/refs/heads/main/docs/advisories/), and its `git log` of `pki/` and `ssl/` since the pin: not every repair has an advisory |
| curl | [curl/curl](https://github.com/curl/curl/issues) | [curl.se/docs/security.html](https://curl.se/docs/security.html), by version |
| nghttp2 | [nghttp2/nghttp2](https://github.com/nghttp2/nghttp2/issues) | [its advisories](https://github.com/nghttp2/nghttp2/security/advisories) |
| Mbed TLS | [Mbed-TLS/mbedtls](https://github.com/Mbed-TLS/mbedtls/issues) | [its advisories](https://mbed-tls.readthedocs.io/en/latest/security-advisories/) |
| zlib (Chromium's) | [madler/zlib](https://github.com/madler/zlib/issues) | Chrome's release notes |
| Brotli | [google/brotli](https://github.com/google/brotli/issues) | the notes of [its releases](https://github.com/google/brotli/releases): it publishes no advisories |
| SQLite | [its forum](https://sqlite.org/forum/forum) | [sqlite.org/cves.html](https://www.sqlite.org/cves.html) |
| libjpeg-turbo | [libjpeg-turbo/libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo/issues) | [its advisories](https://github.com/libjpeg-turbo/libjpeg-turbo/security/advisories) |
| libwebp | [issues.webmproject.org](https://issues.webmproject.org/issues?q=status:open%20webp), and its `git log` since the pin | Chrome's release notes |
| dav1d | [videolan/dav1d](https://code.videolan.org/videolan/dav1d/-/work_items) | [videolan.org/security](https://www.videolan.org/security/), and its NEWS |
| Expat, a commit of its main branch and no release: 2.11.0 has not the repair of CVE-2026-141595. **It goes to 2.12.0 when that is out** | [libexpat/libexpat](https://github.com/libexpat/libexpat/issues), and [#1160](https://github.com/libexpat/libexpat/issues/1160), which counts the faults that it does not name | its Changes, by version |
| NanoSVG. Open there and repaired here, around the library: [#288](https://github.com/memononen/nanosvg/issues/288), [#290](https://github.com/memononen/nanosvg/issues/290), [#295](https://github.com/memononen/nanosvg/issues/295), [#296](https://github.com/memononen/nanosvg/issues/296), [#303](https://github.com/memononen/nanosvg/issues/303), [#304](https://github.com/memononen/nanosvg/issues/304) | [memononen/nanosvg](https://github.com/memononen/nanosvg/issues) | the same list |
| Zig, whose standard library and compiler runtime are in the program | [ziglang/zig](https://codeberg.org/ziglang/zig/issues), and [the older ones](https://github.com/ziglang/zig/issues) | the same lists |

### Damaged pictures

A picture is a stranger's file, and one that ends its decoder ends the browser. The suite tries a thousand changed files of each format in each run (`tests/platform/damaged_pictures_test.zig`); a release tries a million, on the code, the modes and the checks that it ships, and so does a change of a decoder or of a decoder's pin. On an x86-64 and on an arm64 Linux host:

```bash
zig build damaged-pictures -j2 -Dtarget=<x86_64|aarch64>-linux-gnu.2.31 -Dcpu=baseline
./zig-out/bin/damaged_pictures --out=<a new directory> --seed=<a new number> --jobs=<n> tests/wpt tests/platform/fixtures <the suites below>
./zig-out/bin/damaged_pictures_guarded --out=<another> --seed=<another> --turns=250000 --jobs=<n> tests/wpt tests/platform/fixtures <the same>
```

It exits 0 when each file was a picture or none, in less than ten seconds, in the memory that its picture may take, and the same picture twice, with other memory below it. Else `report.txt` says what ended, where, and names the smallest file that does it: that is an issue at once, and the file goes into the tests with the repair. The second program has blocks of memory that end where a page may not be touched, and finds who reads or writes behind them. On 32 cores the first takes about an hour and the second half of one.

The decoders' own suites have what no page has. By their commits: [libavif](https://github.com/AOMediaCodec/libavif) `5fe987bb5a79` (`tests/data`), libjpeg-turbo's [seed-corpora](https://github.com/libjpeg-turbo/seed-corpora) `4721f5ca25f5`, [pygif](https://github.com/robert-ancell/pygif) `741b282047e0`, [bmpsuite](https://github.com/jsummers/bmpsuite) `555e43af40c3`.

What changing real files does not reach is what nobody writes: three million changed drawings had shown nothing of GitHub #1566. The tool has the words that each reader knows, and makes drawings of nothing else; a new format, or a new word that a reader takes, goes into its lists (`tests/platform/picture_damage.zig`).

## Branches and tags

- The release branch `X.Y` (`0.1`), from the release commit (`step tag`); patch releases are cut from it. **Where main has gone on with the next version** (GitHub #2009) the branch comes first: it begins at a commit of main, the version's commit is made on it, and it is pushed when the release begins (`git push origin <sha>:refs/heads/X.Y`). From then on its head is the released commit, and the steps refuse any other.
- The release tag `vX.Y.Z`, annotated, on the branch's commit (`step tag`, which looks once more that main is green and no issue is open, and moves no name that is there). The library's release `libcrane-vX.Y.Z` is created by the release tool at the same commit.
- A patch release `vX.Y.N` is a commit on `X.Y`: fixes are cherry-picked from main (`git cherry-pick -x`), the zon's version bumped to `X.Y.N` in the same branch, gated as main is, then tagged.

## Building and publishing

The release runs on one Linux host from the first step to the last, for its proofs and caches are there: linux-2, while linux-1 measures the round. The macOS targets are built on **the macOS signing host, macos-2** (its release keychain signs them: [Signing](#signing)). Everybody else's builds are kept off both by the pool's no-build list; a host is never closed for a release. It holds both hosts' window queues as the nightly does, so run it outside the nightly (from 2:00 AM).

### The tool

Built from the release commit into its own prefix, never the nightly's (`CRANE_SPARK_SSH=false`: linux-2 gives none of the builds to another host):

```bash
export TZ=America/New_York PATH="$HOME/crane-bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
export CRANE_RELEASE_ZIG="$HOME/crane-bin/zig" CRANE_RELEASE_ROOT=/opt/crane CRANE_MAC_HOST=macos-2.local
export CRANE_CHECK_ARM64=spark-1.local CRANE_CHECK_MAC=macos-4.local CRANE_SPARK_SSH=false
git -C /opt/crane/src fetch --depth 1 origin $SHA && git -C /opt/crane/src reset --hard FETCH_HEAD
(cd /opt/crane/src && zig build release-tool -j2 --cache-dir "$HOME/crane-release-assets/caches/release-tool" --prefix "$HOME/crane-release-assets/tool-release" --summary line)
T="$HOME/crane-release-assets/tool-release/bin/crane_release"
```

Start `rehearsal` and `release` so that they outlive the connection (`nohup "$T" step rehearsal vX.Y.Z --commit=$SHA --go > ~/rehearsal.log 2>&1 &`). `"$T" mac-check` asks the signing host alone, in seconds.

### What a run does

A dry run (`step rehearsal`) and the release (`step release`) are one run, `crane_release release vX.Y.Z --commit=$SHA [--dry-run]`; the dry run signs and notarizes too, and publishes nothing.

What it does (the nightly's run, `publishRun` in main.zig): it refuses a tag whose version is not build.zig.zon's at `<sha>`, or that origin's tag does not name `<sha>`; it reads what is new from CHANGELOG.md at `<sha>` and refuses a version that has no section there, an empty one, one with a placeholder left, or one too long for GitHub, and any other page with a placeholder left ([below](#readme-changelog-and-crane-www); a dry run goes on and names each); before anything builds it asks the signing host (`CRANE_MAC_HOST`, one ssh call: `checkSigningHost`, GitHub #494) for what a macOS release host needs ([Release host prerequisites](#release-host-prerequisites), Rosetta 2 among it) and what signing needs - the release keychain and its password file, one valid Developer ID Application identity in it (or the one `~/.crane-release/identity` names), the notarytool profile answering `notarytool history` - and refuses, naming each thing missing, as it does when a nightly or dry run holds that host (the two would share its release root's checkout); builds the four targets as `crane` (`-Dchannel=release -Dcrane-version=X.Y.Z -Dcrane-git-sha=<sha>`), as many builds at a time as each host has memory for ([What runs at the same time](#what-runs-at-the-same-time)), each checked for its linkage and floors, smoke-run, crashed below a page's script to read its trace (`crane --smoke-crash=script`; a trace that says one frame over and over, or that does not come through the engine down to `main`, ends the build: `traceProblem` in [`tools/release/smoke.zig`](../tools/release/smoke.zig), GitHub #1102), and on macOS signed, notarized and both again; packages and scans each asset; runs the package check (crane-lib fetched by URL and hash, its Zig and C consumers print `ran 42`); uploads the debug files to Sentry and archives them (a release's are never pruned); then publishes:

- **`vX.Y.Z`, "Crane X.Y.Z"**, the latest release (never a pre-release): `crane-vX.Y.Z-<target>.tar.gz`, `crane-vX.Y.Z-<target>-symbols.tar.gz` for each of linux-x86_64, linux-arm64, macos-arm64 and macos-x86_64, `crane-vX.Y.Z-macos-<arch>.notary.json` (Apple's notarization logs), `SHA256SUMS.txt` (the tarballs), and its notes: what is new, which is the version's section of CHANGELOG.md with a link to the full diff from the release before (`changes.releaseSection`), the assets with how each was checked, and the install line pinned to the tag.
- **`libcrane-vX.Y.Z`, "libcrane X.Y.Z"**: `libcrane-vX.Y.Z-<target>.tar.gz` and its `SHA256SUMS.txt`, never marked latest.

Neither is pruned: retention deletes `nightly-*` tags only ([`tools/release/retention.zig`](../tools/release/retention.zig)). The installer's default is the newest `vX.Y.Z` that GitHub does not mark a pre-release (from its releases API; its feed fallback cannot tell).

## Signing

A release's macOS program is signed with the Developer ID and notarized ([ruling rel01-3]); nightlies are not, and signing never blocks a nightly. [`tools/release/signing.zig`](../tools/release/signing.zig) holds the steps, which `build-target` runs on the macOS host for a release's macOS target, after its smoke and before its archive is written (so the tarball and `SHA256SUMS.txt` hold the signed program):

1. **Unlock** the release keychain, `~/Library/Keychains/crane-release.keychain-db`, with the password in `~/.crane-release/keychain.pass` (mode 600), through `security -i` on its standard input: the password is never on a command line or in a log. It is locked again when the last program on that host is done.
2. **Sign** the one Mach-O, `bin/crane` (`lib/libcrane.a` is a static archive and the `.dSYM` is debug information; neither is signed): `codesign --force --options runtime --timestamp --entitlements tools/release/crane.entitlements --keychain <keychain> --sign "Developer ID Application" bin/crane`. The hardened runtime is what notarization requires; [`crane.entitlements`](../tools/release/crane.entitlements) holds `com.apple.security.cs.allow-jit`, without which V8 cannot map its generated code under it. The identity is named, never read; a keychain with more than one Developer ID names the one to use by its SHA-1 in `~/.crane-release/identity`.
3. **Notarize**: `ditto -c -k --keepParent bin/crane <zip>`, then `xcrun notarytool submit <zip> --keychain-profile crane-notary --keychain <keychain> --wait --output-format json`. Anything but `Accepted` fails the target; `notarytool log` writes Apple's log, published as `crane-vX.Y.Z-<target>.notary.json`. A program outside an app bundle cannot carry a stapled ticket (stapling works on apps, disk images and installer packages), so Gatekeeper checks it online the first time it runs.
4. **Check** it as a user's Mac will: `codesign --verify --strict`, `codesign -dvv` showing a Developer ID Application authority, the runtime flag and a timestamp, and `spctl -a -vv -t open --context context:primary-signature` answering `accepted` with `source=Notarized Developer ID`. The smoke then runs again, on the signed program. A release refuses a macOS program that is not signed and notarized (`signing.gate`).

**The signing host (macos-2) holds**, set up once by the account holder with `tmp/remote/macos-signing-setup.sh`, nothing of it in this repository, a log or a message (`crane_release mac-check` checks it: it unlocks the keychain the way signing does, the password from its file into `security -i`'s standard input, logs only verdicts, and leaves the keychain locked if it was):

- the keychain above, holding the **Developer ID Application** certificate and its private key, and Apple's **Developer ID G2 intermediate** and **DeveloperIDCA** certificates - without the intermediates the identity is invalid there (`security find-identity -v -p codesigning <keychain>` lists it as valid only with them);
- the notarytool credentials `crane-notary` in that keychain, an App Store Connect API key (`xcrun notarytool store-credentials crane-notary --key <AuthKey_ID.p8> --key-id <id> --issuer <issuer> --keychain <keychain>`);
- the release root `/opt/crane`, the macOS V8 archives and `sentry-dsn`, as any macOS release host ([Release host prerequisites](#release-host-prerequisites)).

**Renewing the certificate.** A Developer ID Application certificate is valid five years; programs signed with a timestamp stay valid after it expires, but nothing new can be signed. Before it expires, the account holder creates a new one (Apple Developer, Certificates, "Developer ID Application"), imports it with its key into the release keychain (`security import <cert.p12> -k <keychain> -T /usr/bin/codesign`, then `security set-key-partition-list -S apple-tool:,apple: -k "$(cat ~/.crane-release/keychain.pass)" <keychain>` so codesign uses it without a prompt), removes the old identity (or names the new one's SHA-1 in `~/.crane-release/identity`), and checks with a release dry run (`--dry-run` signs and notarizes too).

**Rotating the API key.** Create a new App Store Connect API key (Users and Access, Integrations, Team Keys; the Developer role suffices), store it under the same profile name (`xcrun notarytool store-credentials crane-notary ...` replaces it), check with `xcrun notarytool history --keychain-profile crane-notary --keychain <keychain>`, then revoke the old key. Rotate at once if the `.p8` file may have been exposed.

## Verifying a release

From the published files, on machines with nothing of Crane on them: no toolchain, no caches, no `~/.crane`.

**`step check`** ([`tools/release/release_checks.zig`](../tools/release/release_checks.zig)) does so on three hosts, in about four minutes, and says of each thing whether it is right:

- in a container of Ubuntu 20.04, the glibc 2.31 floor, on the release host (the image is named by its digest, and goes again), and on an arm64 host that did not build it (`CRANE_CHECK_ARM64`), in a home directory of its own: the installer from <https://crane.casa/install>, with `--version` and without, `crane --version`, a page, the sums of every published file, and [the C example](../examples/c-consumer/main.c) against the library, by pkg-config;
- on a Mac that did not build it (`CRANE_CHECK_MAC`), in a home directory of its own: the installer, `crane --version`, a page, the C example, `codesign --verify --strict`, and `spctl`, which has to answer `accepted` and `source=Notarized Developer ID`.

**By hand, on a new account of a Mac** (System Settings, Users & Groups), Apple silicon and once an Intel Mac or Rosetta: download the macOS asset with Safari and run its `bin/crane` from Finder's extracted folder. Gatekeeper opens it with no warning.

**From the release before it** (`step check`, on both Linux hosts): that one is installed, a page keeps something in a profile (`--user-data-dir`), then the installer is run without `--version`. `crane --version` says the new version, and everything is there that the page had kept: localStorage, cookies, IndexedDB, the Cache API. `--rollback` goes back, and the older program still opens that profile. Main of 2026-12-25 opens what 0.1.0 wrote, and 0.1.0 what main wrote after it.

## README, CHANGELOG and crane-www

- README.md and crane-www carry `{{RELEASE_DATE}}`, `{{GEN_*}}` and `{{MCP_*}}` placeholders, for the generation (its numbers as `wpt-progress` prints them, which are the results site's) and the MCP comparison ([Preconditions](#preconditions)); main fills them in the last commit. A placeholder is `{{NAME}}`, in capitals. `step numbers` names each that is left in any page, and a release with one ends before it builds anything. The pages with placeholders are on a branch of their own until that day: on main a reader would see them.
- **CHANGELOG.md's section `## [X.Y.Z] - <date>` is the release's page on GitHub** (GitHub #1500), whole: what is new first, then what broke, for a reader who has the release before it. Its links to files of the repository lead to the tag there, and each of its paragraphs is one line there, since GitHub shows every line end of a release's notes. It may have 100,000 characters; GitHub takes 125,000 for the notes, of which the assets and the install text need some thousand. `crane_release changes vX.Y.Z --repo=<checkout>` prints what the page will say, or what is missing; the release and its dry run read it before they build anything.
- crane-www (`~/projects/crane-www`, its own repository; its README and DESIGN.md say how): the release is drafted on its `release-X.Y` branch with the same placeholders; main fills them, checks `grep -rn '{{' index.html get-started releases sitemap.xml` prints nothing, merges it and publishes the site after the GitHub release exists (its links name the tags), then tags it `vX.Y.Z`.

## After the release

- **Main's next version** ([ruling rel01-2] R3): on main, build.zig.zon's `.version` is the next minor version's pre-release, `"0.3.0-dev"` after 0.2.0 (the one edit; `zig build test` runs the lint), merged as any change.
- **The milestone and the branch** (`step after`): the milestone `X.Y` is closed - the next minor version's is open already, and there is none for patches (below) - and the branch `X.Y` protected: changes by pull request alone, for administrators too, no forced push, no deletion. The protection asks for no approving review (as main applied it to `0.1` on 2026-12-15): with one maintainer, one required approval would block every patch release, since GitHub never lets an author approve their own pull request.
- **Private vulnerability reporting**, which SECURITY.md points to, is on since 0.1.0 (`gh api repos/crane-casa/crane/private-vulnerability-reporting`).

## Patch releases

**There are no patch releases for now** (the user, 2026-12-16 10:10 AM ET: "until I say differently I don't want us to do patch releases of versions ... we're going to focus on the next version for bug fixes rather than intermediate patch releases"). A bug found in a released version, crashes included, is fixed on main and ships in the next minor version; its issue goes in that version's milestone, never an `X.Y.N` one. The steps below stay for when patch releases resume.

1. Cherry-pick each fix from main onto `X.Y` (`git cherry-pick -x <commit>`), as a pull request into the protected branch; nothing new, nothing that changes a dependency pin unless that is the fix.
2. In the same branch, bump build.zig.zon to `X.Y.N` - the one edit.
3. Gate the branch's head as main is gated (native gates on both OSes, the release smoke; a WPT A/B against the previous release's commit for the fixes' directories).
4. Tag `vX.Y.N`, then [Dependencies](#dependencies-and-their-tags) (only a changed pin needs a new tag or mirror) and [Building and publishing](#building-and-publishing) with `vX.Y.N` - its notes' "Changes since" is from `vX.Y.(N-1)`.
5. [Verify](#verifying-a-release), and close the `X.Y.N` milestone.

## Rolling back

- **Before the GitHub release is published** (a failed target, a refused signature): nothing was published; fix, and run again. Delete the tag only when the fix needs another commit: `git push origin :refs/tags/vX.Y.Z` and `git tag -d vX.Y.Z`, then tag the new commit.
- **After publishing**, a bad release is never replaced in place: its assets and tag stay (a SHA-256 users already checked must keep naming those bytes). Mark it so on GitHub (`gh release edit vX.Y.Z --repo crane-casa/crane --prerelease --latest=false` takes it out of the installer's default, which then installs the previous release; say why in its notes), and publish the fix as `vX.Y.(Z+1)`. A user goes back with the installer: `--rollback`, or `--version v<previous>`.
- A crane-www page goes back with a revert in its repository.

## Reference

### Channels

A build is for one channel, `-Dchannel=release|nightly` (default `release`; [`tools/crane_channel.zig`](../tools/crane_channel.zig)). The nightly tool passes `-Dchannel=nightly`. The channels install side by side, as Chrome and Chrome Canary do, so everything two installs could share has a name per channel:

| | release | nightly |
| :--- | :--- | :--- |
| binary (without its debug information: its `.dSYM` or `.debug` is the `-symbols` asset) | `bin/crane` | `bin/crane-nightly` |
| the C ABI library's release | `libcrane-vX.Y.Z` | `libcrane-nightly-YYYY-MM-DD` |
| `--version` and the startup banner | `crane 0.1.0 (<commit>)` | `crane-nightly 2026-12-03 (<commit>)` |
| default profile directory name (macOS / XDG) | `Crane` / `crane` | `Crane Nightly` / `crane-nightly` |

The channel is fixed when the binary is built, never read from the name it was started by. The engine's startup snapshot is built into the binary and into `libcrane.a` (GitHub #211): the V8 adapter embeds the blob its generator wrote for the build's target - natively, or under Rosetta 2 or qemu-user for another architecture of the build machine's OS - and `browser` process.zig starts from it (`own_snapshot`). So a copied, moved or linked binary starts with it, and no asset ships a snapshot file; a target whose generator the build machine cannot run (another OS) carries none, and says why when it starts. Each target's build runs that generator a second time, and the program and the library have to hold, byte for byte, what it writes then: a target of which they do not is not released (`startupDataProblem` in [`tools/release/release_checks.zig`](../tools/release/release_checks.zig), GitHub #2621). The release smoke fails a program whose output says "starting without a snapshot" (`tools/release/smoke.zig`). The `snapshot` build step still writes the file, `zig-out/bin/crane_snapshot.bin`, for a host that passes one explicitly (`snapshot_path`, an override). The CLI keeps no profile on disk unless `--user-data-dir` names one; the default directory names are what a host gets from `platform.defaultDataDirectory`.

**The installer's addresses** are <https://crane.casa/install> and <https://crane.casa/install-nightly>, which adds `--channel nightly` (GitHub #579): the installer's help, the release notes and the documents print them. The website (crane-casa/crane-www) keeps no copy of the installer. Each address is a few lines of shell that download `https://raw.githubusercontent.com/crane-casa/crane/main/install` and run it with the options given, so [`install`](../install) stays at the repository's root, and a change of it reaches users minutes after its push to main. The raw address goes on working: the notes of older releases print it.

The one-line installer at the repository's root ([`install`](../install)) installs the newest release, or with `--channel nightly` the newest nightly, each channel in its own `~/.crane/<channel>/<tag>/`; `tests/release/install_test.zig` runs it against fixture releases, its menu on a pseudo-terminal (`script(1)`), and `tests/release/install_logo_test.zig` holds its mark to crane-www's (GitHub #215). It reads the three assets above as the release tool publishes them and puts them in one directory per nightly, `~/.crane/nightly/<tag>/`, so `current`, `previous`, `--rollback` and `--uninstall` cover every part:

| part | from | into `<tag>/` |
| :--- | :--- | :--- |
| program (`cli`) | `crane-<tag>-<target>.tar.gz` (the nightly's release, its `SHA256SUMS.txt`) | `bin/crane-nightly` (its snapshot inside); linked as `~/.local/bin/crane-nightly` |
| debug symbols (`symbols`) | `crane-<tag>-<target>-symbols.tar.gz` (the same release and sums) | `bin/crane-nightly.dSYM` or `bin/crane-nightly.debug`, beside the program, where `std.debug` looks |
| library (`lib`) | `libcrane-<tag>-<target>.tar.gz` (the `libcrane-<tag>` release, its own `SHA256SUMS.txt`) | `lib/libcrane.a` (its snapshot inside), `lib/crane-link.txt`, `include/crane.h`, and `lib/pkgconfig/crane.pc`, which the installer writes from `crane-link.txt` |

A change to these asset names or layouts is a change to the installer too. On a terminal the installer's menu chooses the parts; `--components=cli,lib,symbols` (or `--cli`, `--lib`, `--symbols`) chooses them for CI and Docker; with neither, and no terminal for the menu, it installs nothing and prints the flags.

### The counted profile

The release crane is optimized with a count of how often each block of its own code runs while pages do what pages do (GitHub #790), as Chrome's release is. The optimizer then puts in line what is called often, keeps apart what never ran, and lays blocks and functions out by use. Nothing of a page's meaning depends on it: code that the profile does not know is compiled as if there were none. No safety check goes with it, and the release tool asks each program to prove that (`crane --smoke-crash=hot-check`: a check that no page ever failed, in a function that every page runs, ends the process).

**Which builds have it.** The release crane and the production WPT runner, which is the release crane's build, on every target. The library has none: no archive is optimized at its link. Their modes say so: `crane.modes` ends its first line in `counted profile`. `-Dcounted-profile` chooses it:

| Value | What the optimizer is told |
| :--- | :--- |
| `pinned` (the default) | The profile that `build.zig.zon` names, `counted_profile`: a release asset of [crane-casa/build-files](https://github.com/crane-casa/build-files), held by its content hash as every other package is |
| `none` | Nothing of how often its code runs. The program is divided by the pinned profile's list all the same ("which of the compiler's functions run", below). **Both sides of a comparison of two builds take this**: a function that a change touches has lost its counts, and the change would be charged for them. `perf_bench window` refuses a side that has a profile |
| a file | That profile: one just recorded, before it is published |

**What it is recorded on.** The pages of [`tests/profile`](../tests/profile/README.md), the TodoMVC apps of the framework matrix, a list of web platform tests, and on Linux the program's start with nothing in it, with a first small page, from a server and from the disk, and with a client. None of them is a page of the performance suite, so a published figure is what a page gets that nobody trained on.

**What a Linux profile says besides: which functions run when** (GitHub #1704, #1868). From its start until it rests, its servers waiting for a client, the release crane runs some 4,000 of its 137,000 functions, 7 MB of 90. The linker had them all over the program. The system maps 64 KB of a file around each page that a process touches, so a browser that did nothing held 27 MB of its code in memory. The profile ends in a list of the functions that run, the engine's and the C libraries' among them, in groups: what runs until the program rests, what a first small page needs beside that, a client, the first page that a client goes to, and its leaving; then what the training pages run, by how many of them do. The optimizer's step marks the groups in what the last link takes, and with each function the constants that it names ([`by_use.zig`](../tools/release/by_use.zig)), and a linker script of a line for each group puts them in front, in that order. No function is another one for it. The release's report (`crane.counted`) says how much stands in front, and that a list is too old.

`record-profile` makes the list as well: it opens the recording program with nothing, with a small page, with a client that opens a page over the DevTools protocol, goes to a small one and leaves, with each page of `tests/profile` and with an agent's session, and sees which functions are called at all ([`first_calls.zig`](../tools/release/first_calls.zig)). macOS has no such list: Zig's linker for it takes no script, and what macOS says that a process holds leaves out the pages that it has from a file. To see what a program holds: `crane --remote-debugging-port=0 --mcp-port=0`, and the lines of its file in `/proc/<pid>/smaps`, the one that is `r-xp` for the code and the ones that are `r--p` for the constants.

The list can be made anew without the counts, which take hours: `counted_profile lists --program=<a Linux crane with its symbols> --pages=tests/profile --work=<directory>` makes its runs alone, in a minute, and `counted_profile relist --profile=<the profile> --functions=<names> --lists=<directory>/calls --out=<file>` writes the profile again with what they saw. `<names>` is what `counted_profile optimize --functions=` writes of the program's whole code. A profile whose list is from before there were so many groups is read as it is: its functions stand in three of them.

**What every profile says besides: which of the compiler's functions run** (GitHub #2039). LLVM gets a release in sixteen parts, each in a process of its own, and copies a function only into one that is in the same part. So all functions that run are in the first part, with those that they call, and the rest is spread over the other fifteen by what each is in. The first part alone is optimized a second time, with the counts ([building.md](building.md#a-release-in-five-steps)). The recording says which run: every function that a counter saw, once is enough, and those that LLVM had copied into them ([`made_of.zig`](../tools/llvm_parts/made_of.zig) reads that from the lines of the optimized program). Their names stand at the end of the profile, one a line, and behind them a sum of the name of every function that there was ([`what_runs.zig`](../tools/llvm_parts/what_runs.zig)). A function that is new since then, or changed, counts as one that runs, because nobody has seen that it does not. So it lies beside what calls it, and the first part grows until the list is made again.

A build with `-Dcounted-profile=none` is divided by the pinned profile's list too, so that a comparison is of programs made as the one that ships. With a profile that has no such list, or with `-Drelease-parts=1`, the program is one part.

**Recording one**, on a host that runs the target's programs, from the commit it is for, with the flags that the release tool gives the target's build ([`tools/release/targets.zig`](../tools/release/targets.zig) `zigArgs`):

```bash
zig build record-profile -j2 -Dcpu=baseline -Dtarget=x86_64-linux-gnu.2.31 -- \
  --commit=$(git rev-parse HEAD) --out=/tmp/x86_64-linux.profile \
  --work=/dev/shm/crane-profile --frameworks-dir=$HOME/crane-frameworks
```

On the pool one command does it for every target at once, each on a host of its system (an Intel Mac's program on an Apple silicon Mac, by Rosetta 2), and packs them: `tmp/remote/counted-profile.sh <worktree> <n>`. A busy host changes nothing in a profile, which counts how often and never how long.

It builds the recording program (the release crane, each of whose blocks counts itself), runs the training pages in it, and writes the profile: a text, a line for each function that ran, with its name, the shape it had, and its counts. Names and shapes, never addresses: a function that a later commit changes is compiled without counts, and every other keeps its own, whatever moved around it. Where the compiler ends a name in a number, a release's is made from what the function does ([`names.zig`](../tools/llvm_parts/names.zig)), so the same name is the same function, today and next week.

The recording program is divided as a release is, by the list of the profile that `-Dcounted-profile` names, or else the pinned one, and optimized a second time as a whole, because every block of it is counted. That takes one process of 10 GB or more. Its counts fit a program that is divided the same way, so the new profile has that list again. Beside it `<out>.next` has today's list, and the recorder says how many of the functions that run today were not in the first part. When those are more than a few in a hundred, record once more with `-Dcounted-profile=<out>.next`, and publish what comes of that. The first list of all comes from a program in one part (`-Drelease-parts=1`).

**Publishing one.** All targets' profiles are one package, `counted-profile-<n>.tar.xz`: one directory of that name, with `<arch>-<os>.profile` in it for each. They have nearly the same functions, which xz finds again from one to the next and gzip does not: 4.5 MB instead of 11.9.

```bash
tar -C /tmp -cJf counted-profile-<n>.tar.xz counted-profile-<n>     # the directory that holds the profiles
gh release create counted-profile-<n> --repo crane-casa/build-files --title "Counted profile <n>" --notes "How often each block of Crane ran, for the optimizer of a release (docs/releasing.md)" counted-profile-<n>.tar.xz
zig fetch --save=counted_profile https://github.com/crane-casa/build-files/releases/download/counted-profile-<n>/counted-profile-<n>.tar.xz
```

An asset is never replaced: another profile is another number. One a day would bury the nightlies and versions on Crane's own release page, so these files have a repository of their own (GitHub #1423). A release is then rebuilt from its commit alone, with the same code and the same data ([what may differ](#two-builds-of-one-commit)). A target that has its first profile joins `counted_targets` in `src/platform/kit/kit_build.zig`.

**When to record again: by a program, each working day before the nightly's commit is chosen** (GitHub #2680). At 5 PM ET the landing program reads what main's newest release build says of its profile (`crane.counted`), and has one recorded when 3 in 100 of all counts are gone, or a tenth of what some training page does most ([`tools/counted_bar.zig`](../tools/counted_bar.zig) `isDue`). A release records one of its own, on its own commit, and pins that. A function that changed has lost its counts, and what the profile gives goes with them. A working day takes about 10 in 100, a night nearly none. Measured on x86-64 Linux over the whole performance suite, against the same program without a profile:

| The profile is | Of its counts the program still has | Instructions |
| :--- | ---: | ---: |
| of the same tree | 100 % | 0.890 |
| a day old, a dozen lanes' work | 91 % | 0.912 |
| a week old | 41 % | 0.986 |

Each release build writes how much of the profile its program still has beside it (`zig-out/bin/crane.counted`) and names the functions that weigh the most among those that lost their counts. Its second line is of the pages: the profile says of each page that it was recorded on which functions did most of its work, and the report how much of that the page has lost that lost the most, and the middle one. **The share of all counts hides the pages.** On January 2, 2027 main had lost 5.0 in 100 of them in a night and a morning, one page 14.1 in 100 of what it does, eleven of them in one function, and a change to how lines are broken, which had cost 1 % by itself, read 12 % in a release on a page full of text. Below the bar the report says TOO OLD in capitals, and the nightly's notes say so too. It never stops a build, a merge or a nightly. An old profile costs speed, and it can cost the build more: with 78 % of its counts left, one release took up to 15 GB more memory and 60 % more time than with a profile of its own code, 42 GB and 13 minutes at the link in place of 28 GB and 8. One small function was copied into 1,083 places there ([#1841](https://github.com/crane-casa/crane/issues/1841)). `zig build check-counted-profile` is the same as a check: it fails below the bar.

**What the program does with a new one.** It is recorded for all four targets on main's newest commit, and then checked beside the old one at that commit, on x86-64 and arm64 Linux: both programs are smoked, and every row of the performance suite runs in both, for its instructions and the memory that it holds. The new one goes in when the suite takes no more instructions than with the old one and no row stays over 3 % in three readings. With such a row it waits for a person until 7:45 PM ET and is left out if nobody says yes. Then the package is published, and its entry lands as a change of its own. Whatever fails, the old profile stays, and the log says why. Cycles are read after the night, by the daily round on the quiet host: a new profile lays every function somewhere else, and single rows swing by that alone.

**What is published stays.** The landing program publishes to crane-casa/build-files and to nothing else: a number is used once, and no package there is ever replaced or taken away, because every commit that names it is built with it. About 5 MB a day, none of it in the history of a repository.

**The list of the errors goes with it.** An error is a number in the code, and the compiler gives the numbers out in the order in which it comes to the names. Crane gives them by a list, [`src/base/error_names.zig`](../src/base/error_names.zig), before the compiler looks at any code: a new error then has a number behind all others, and changes only the functions that know it. Write the list again on the commit that a profile is recorded on, before the recording, and never on another day, because a list in another order is other code. A new error stands behind the others, so nothing else changes by it. On Linux first and then on macOS, each on what the other wrote: each system has errors of its own, and what stands in the list stays.

```bash
zig build error-order -j2 -- --update   # without -- --update: which errors have no place in it yet
```

**An aged profile looks like a regression** (GitHub #1703). On December 26, 2026 the day's main could use 80.5 % of a profile that was one day old, and 65 tests took over 5 % more CPU cycles than the day before. The same commit with a fresh profile took 3.2 % fewer cycles over the whole suite, and 11 of the 65 were left. So slow rows of a build under the bar are the profile's until a build with a fresh one has them too. `perf_bench` reads the share from the report beside the binary (`crane.counted`): it stands in every row of the journal (`engine.counted`), in the daily check beside its alert, and on the performance page.

### The form of a profile

A profile directory outlives the program: the next version opens it, and after `--rollback` the version before does. What is out does not learn any more, so the new version has to keep to what the old one can take ([a lesson](lessons/testing-go-back-after-the-new-version-has-written.md)). In this order:

1. **A record keeps its form.** A new field stands at its end, and the old version has to read past it.
2. **Else the record gets another key**, one that the version before does not look at. It is not there then for the older one. That is right for a cache, whose entries a page fetches again (Cache Storage, GitHub #1697), and wrong for what cannot be had again.
3. **Else the number goes up:** `form` in [`src/browser/profile_stores.zig`](../src/browser/profile_stores.zig), which a profile says in its file `CRANE_VERSION` (GitHub #1699). Each Crane that knows only a lower number stays away from the profile and says why. Without that it would delete the cookies that it cannot read, and open databases empty. Whoever goes back needs another directory then, so the release's notes say it under "Breaking".

0.1.0 looks at no number. It is of form 1, and so is 0.2.0. `step check` tries it before each release's page says that both versions use one directory: there, back and there again, and each of them writes.

### What a release has of compiler_rt

Zig's compiler_rt has what the compiler itself calls - a division of 128 bits, the stack's probes - and beside it `memcpy`, `memset`, `memcmp`, `strlen` and the functions of the math library, compiled for the target's oldest processor. It is one object: a program that needs any of it has all of it, before what the system's C library has. So the release crane and libcrane.a take a compiler_rt without those names (GitHub #1220): [`tools/release/host_runtime.zig`](../tools/release/host_runtime.zig) reads the toolchain's `lib/zig/compiler_rt.zig`, has its function `symbol`, through which every export goes, leave them out, and build.zig (`hostRuntime`) compiles that beside the toolchain's other files.

**With another toolchain** the build may end with `NoExportFunction` or `TwoExportFunctions`: that file exports in another way then. Look how it does it now (`grep -n '@export' lib/zig/compiler_rt.zig`, and in the files beside it), change `export_function` and `forHosts` to say no there to the names in `c_library`, and give tests/release/host_runtime_test.zig the new shape. That the result is right is in two tests, which read the names that the files define: `zig build test-launch -j2 -Dspec=release '-Dtest-filter=*host_runtime*' '-Dtest-filter=*counted_profile*'`. A new function in it fails the first of them, which has the whole list of the names that are left: one that every C library has belongs into `c_library`, one that glibc and musl alone have into `c_library_of_linux`, and any other into the test's list. In a hurry a release can do without: `systemRuntime` empty, and `bundle_compiler_rt = true` for libcrane.a, are what it was before. It costs 2 to 4 % of a page's instructions: 97 to 7,284 million for each of seven recorded pages without these names, 99 to 7,538 million with them (x86-64 Linux, December 28, 2026, medians of five loads).

### The list of public suffixes

Mozilla's [Public Suffix List](https://publicsuffix.org/) says which hosts are one site: `a.example.com` and `b.example.com` are, two customers of a shared host are not. Cookies, `SameSite` and the partitions of storage go by it, and the cookie standard asks for a recent one (RFC 6265bis, 8.9). Crane compiles it in: [`src/url/public_suffix_data.zig`](../src/url/public_suffix_data.zig), with its version and its commit at the top. From November 8, 2025 to December 23, 2026, 797 rules came and 129 went (GitHub #1627).

It is made anew before the freeze of each release, as a change with its own gates:

```bash
curl -fsSL -o tmp/public_suffix_list.dat https://publicsuffix.org/list/public_suffix_list.dat
zig run tools/url/generate_psl.zig -- tmp/public_suffix_list.dat src/url/public_suffix_data.zig
rm tmp/public_suffix_list.dat
```

The tool refuses a list that is cut off, and writes a rule with letters outside ASCII as hosts are sent (`xn--55qx5d.cn`). `tests/url/nightly1_suffix_list_test.zig` holds the file to publicsuffix.org's own test vectors. It names some rules that came and two that went, and one of those can change again.

The nightly says each night how old the list is, and raises an ALERT when it is more than 60 days ([`tools/release/suffix_age.zig`](../tools/release/suffix_age.zig)).

**A newer list and a profile directory that an older Crane wrote** (GitHub #1628). A new rule cuts a host's pages into more sites, and one that goes joins them:

- A page that is not inside another site's page finds its `localStorage`, its databases and its caches again, under the name that they had (`StorageKey.keptName`, [`src/storage/standard.zig`](../src/storage/standard.zig)). The older Crane finds them there too, after a `--rollback`.
- A page inside another site's page has the storage of the site that the new list gives, and that is empty at first. The older one was of several sites together.
- A cookie for a whole domain that is a public suffix now is sent to nobody. It stays in the profile until it runs out.
- A partitioned cookie is of the site at the top, and is not found under another one.

The last lines are of the list of what runs when: how many of its functions the program has, and how much of its code stands in front. **A list is old when the engine is another one**, whose functions have other names, and it grows old as Crane changes, more slowly than the counts do: it asks for a function's name, not for its shape. Below 75 % the report says `THE LIST IS TOO OLD`, and `check-counted-profile` fails. Until the profile is recorded again the program is laid out by what the list still knows, which costs memory and nothing else. With a profile that has no list the report says that there is none.

### The release notes

A release's are its section of CHANGELOG.md ([above](#readme-changelog-and-crane-www)). A nightly's "## Changes since <previous>" section - the nightly before, or a release that came out after that one - is built at publish time ([`tools/release/changes.zig`](../tools/release/changes.zig), `render`) from the first-parent commits of the window, and the notes are the merge commits' own trailers, written by the integrator at merge time ([docs/agents/working-on-crane.md](agents/working-on-crane.md), "The release note on every merge"):

```
Release-note-category: New|Breaking|Performance|Correctness|Fixes|Internal
Release-note: **Short bold lead** (#123): one plain sentence a user can read.
 - or sub-bullets, each on a line that starts with a space
```

- Keys are read in any case, at the start of a line; a note's continuation lines start with a space or tab, and a blank line or any other line ends it. The first line is the entry's bullet (a leading `- ` is dropped); the other lines are de-indented by their common indent and printed under it. A `Release-note` belongs to the `Release-note-category` line before it, and a message may carry several of each.
- The section prints a heading per category that has an entry, in the order New, Breaking, Performance, Correctness, Fixes; then "### Other changes" (below); then "### Issues closed" and the Full diff line, as before. Entries run in merge order, oldest first. Entries of one category whose first lines are identical are one entry, their other lines in merge order: a lane that merges in batches gives each the same lead and each its own sub-bullets.
- `Internal` leaves a merge out and takes no note. A category with no `Release-note`, a `Release-note` before any category, an unknown category, an empty note or an `Internal` with a note makes the trailers unusable.
- **The public-text guard** is the one that cleans commit subjects (`changes.leaks`): no lane name, ruling id, host, local path, queue number, warm slot or process word, and no note line that starts with `#`. A note that fails it is **refused at publish**: it is never printed, and its merge falls back as an untrailered one.
- **A merge with no usable trailer** (every merge before 2026-12-17, and any the integrator forgets) falls back to its cleaned subject under "### Other changes", and the publish step prints `WARNING release notes: commit <sha> (<subject>): <why>` for each one in the nightly's log, so a gap is never silently flat. A direct commit that cleans to tooling (docs, tests, merge-gate and the like) is left out without a warning.
- A window with no trailer at all still asks the written-summary seam (`prose.zig`, the model on OpenRouter) for the summary above the lines, as before; one trailered merge turns the seam off for that nightly. The seam stays only for those old windows.
- **The check before a merge**: `merge_gate --check-message=<file>` on the drafted merge message (tools/merge_gate.zig). It uses `changes.checkMessage`, the code the publish step runs, and it alone refuses a note that names one or two of Chrome, Firefox and Safari and not all three (the user, 2026-12-26): the publish step prints such a note, because a merge that is made keeps it.

### Release host prerequisites

- **macOS (the nightly's Mac, macos-1, the signing host, macos-2, and any Mac a dry run takes):** Xcode (the system `cc`, `codesign`, `xcrun notarytool`; the library consumer links with the system's `cc`), and **Rosetta 2** (`softwareupdate --install-rosetta --agree-to-license`): the macos-x86_64 target runs its x86_64 snapshot generator and its smoke under it, and without it that target fails minutes in (`InvalidExe`; `arch -x86_64 /usr/bin/true` answers "Bad CPU type in executable"; the 0.1.0 dry run, 2026-12-15). Every dry-run Mac probe and the release's own check ask for it (`nightly_hold.macProbeScript`); the release asks the signing host for its keychain, identity and notary profile too ([Signing](#signing)).
- **Linux (the nightly's host, linux-1, and any Linux host that takes it over):** `qemu-user` and Ubuntu's `libc6-arm64-cross` (the linux-arm64 smoke and library consumer run under `qemu-aarch64 -L`), and `llvm-objcopy` of LLVM 21 on PATH (Ubuntu: `llvm-21`/`llvm`), which strips the program into its `.debug` file. The tool reads `llvm-objcopy --version` and fails the target if it is missing or of another major version (`tools/release/targets.zig` `llvm_objcopy_major`), so moving to another LLVM is a change made there. GNU objcopy cannot read the aarch64 binary and the pinned toolchain's `zig objcopy` cannot strip these (12-07).
- **Network:** a cold build fetches its packages from GitHub only. BoringSSL's source, which boringssl.googlesource.com makes on demand (a 503 there failed a cold build on 2026-12-07), comes from a byte-for-byte mirror, the release asset https://github.com/crane-casa/boringssl/releases/tag/source-5b83e5d1abf0, with the same content hash (GitHub #209). A new BoringSSL pin gets its own mirrored asset the same way: download googlesource's `+archive/<commit>.tar.gz` into an empty directory, upload it unchanged to a `source-<short commit>` release of that fork, and check that `zig fetch <asset URL>` into an empty global cache prints the hash `zig fetch` gives for googlesource's URL before build.zig.zon names it.
- **Both release hosts:** `~/crane-release-assets/sentry-dsn` (the DSN built into the binary); on the Linux host also `sentry-auth-token` (an organization token, owner-only) and `sentry-project` (`<org>/<project>`), which the nightly's debug-file upload reads before it publishes anything.

### What runs at the same time

A run has nine builds: the package check, and the program and the library of each of the four targets. None needs another one, and a release build is one thread for most of its time, so each host makes all of its own at once, as far as its memory goes ([`tools/release/phases.zig`](../tools/release/phases.zig); `tests/release/nightly_phases_test.zig` pins it). The two hosts work beside each other.

- **Memory decides.** A build starts when what it takes at its peak is free (the last column below; `program_memory_gb` and `library_memory_gb`, [`tools/release/targets.zig`](../tools/release/targets.zig)). What is free is what the host says it has available, less what the builds under way have yet to take of theirs ([`tools/release/host_memory.zig`](../tools/release/host_memory.zig)). A build that does not fit waits, and the log says for what. The host is asked again when another build ends and every minute, because the lanes' builds give memory back too; a host that has room for none of them makes one at a time. The programs start before the libraries: a program is optimized as a whole after its compile, and takes longer.
- **What a build takes is what all of its processes hold together**, not the largest one: a program is made by several, some of them beside each other ([docs/building.md](building.md), "A release in five steps").
- **The figures are kept true by the log.** The tool looks at each build's processes every second, and the build's last line has its time, the most that they held together and what the largest one held; a `WARNING` says when the first is more than is kept free for it.
- **A release's program may hold 12 GB** (`most_program_mb`, phases.zig), so that who builds one needs a computer with 16 ([building.md](building.md#how-much-memory-a-build-takes)). When a build of the night held more, the night is published all the same, and an ALERT on its host's window queue names the target (GitHub #2039).
- **A target's two builds share its cache**, `/opt/crane/cache/<target>`: what both need - the generator of the startup snapshot, the C and C++ objects - is made by the one that comes first, and the other waits for it. Each target's files go to a directory of its own, `/opt/crane/src/zig-out/<target>`.
- **A host is given back when its last build is over.** The checks, the smoke, the archives, the symbols and the upload come after, one target at a time, and hold no window up. The macOS host's part is one command over there, `crane_release build-target macos-arm64,macos-x86_64 --hold`, which gives that host's window queue back itself.
- **A failure stops nothing else**: the other builds go on, and nothing is published.
- **A landing that touches the build or a C file is asked for a part of it**: `zig build check-lib-archives -Dtarget=<target> -Dcpu=<cpu>`, with the words of `tools/release/targets.zig`, compiles the C libraries that the release library has in it for one target and joins them as the library's build does. That is a minute or two the first time and nothing while none of them is another. On December 28, 2026, the library of one target could not be joined for want of a single byte, and no check for this machine's own target had seen it. The landing program asks it for all four targets, two on each system (`archives` and `archives-mac` in `tools/lander/checks.zon`, GitHub #2185).
- **The evening makes the night's builds once**, from the commit that the night will take: `crane_release builds-check --targets=<target>,...`, with the night's own words, where the night makes them (`builds-mac`; the two targets of Linux follow as `builds-linux`). Each program answers its smoke, a C program is linked with each library and run, one failure keeps no other build from being made, and the last line names them all. The night waits for it, so a build that fails is told in the evening and not by a night without a nightly. It packs, strips, signs and publishes nothing.
- **The log** says in each line which target it is about. What a build writes is in a file of its own while it runs, `crane-<tag>-<target>-<program|library>.build.log` among the run's assets (`~/crane-release-assets/builds/<tag>.staging/`, on the Mac `~/crane-release-assets/dist/`); a failed build's stands in the nightly's log whole and in one piece, whichever host it was on.

The eight builds of the nightly of 2027-01-02, the first whose programs LLVM got in parts ([#2670](https://github.com/crane-casa/crane/issues/2670)): the four for Linux at the same time, the four for macOS on a 64 GB Mac two at a time, because 28 GB were still kept free for a program. The libraries as `crane_release library-check` made them on the same day, one after the other beside other work, the first in parts ([#2671](https://github.com/crane-casa/crane/issues/2671)); in one part they had held 21,756, 13,132, 14,955 and 8,809 MB that night:

| Build | Minutes | All its processes together | Kept free |
| :--- | ---: | ---: | ---: |
| linux-arm64, program | 18 | 7,454 MB | 8 GB |
| linux-arm64, library | 33 | 6,475 MB | 7 GB |
| linux-x86_64, program | 19 | 7,391 MB | 8 GB |
| linux-x86_64, library | 30 | 6,876 MB | 8 GB |
| macos-arm64, program | 10 | 6,005 MB | 7 GB |
| macos-arm64, library | 11 | 4,292 MB | 5 GB |
| macos-x86_64, program | 10 | 5,932 MB | 7 GB |
| macos-x86_64, library | 10 | 4,349 MB | 5 GB |

13 GB are kept free for the package check, whose two compiles run together. That is the largest of these builds now.

What is kept free is at least a twentieth more than the most that a build of its kind has held in any run since the way it is made last changed (`tests/release/targets_test.zig` has the most of each). The same build holds more on one day than on another: macos-arm64's program 27,019 MB and 26,741 MB on one evening, when LLVM had it in one part. Until 2026-12-28 one process optimized a program and made its machine code too, and held 38,774 MB for x86_64 Linux and 53,115 MB for arm64 (GitHub #2039).

The nightly of 2026-12-26 was published after 49 minutes, and held the Linux host for 41 of them and the Mac for 46. Beside the lanes' builds the same work took 93 minutes on 2026-12-25 (a dry run of dd86baa82). One build after another, as it was until that day, the nightly held the Linux host for 2 hours 16 minutes and the Mac for 79, and the night before the Linux host for 3 hours 34.

### Which commit a nightly is made from

The one that the branch `proven` of the repository names: the newest commit of main that has passed every check, those that run behind main too (`tools/lander/behind.zig`, GitHub #2180). `lander run` moves the branch. At 8 PM ET it chooses main's newest commit for the night, and every check that has not passed it takes it next. Where no commit has passed everything since the last nightly by 1:30 AM ET, the branch goes to the newest one that passed what stands in front of main and the web tests, and the program says so: a nightly is never left out for that. As long as there is none, a nightly is made from main (`sourceRef` in `tools/release/phases.zig`), and the log's first lines say which of the two it was.

### The tags of a nightly

A nightly's two tags, `nightly-YYYY-MM-DD` and `libcrane-nightly-YYYY-MM-DD`, are made when it begins ([`tools/release/night_tags.zig`](../tools/release/night_tags.zig), GitHub #2207). GitHub refuses a tag to the nightly's token when the commit's files under `.github/workflows` are not those of main's newest commit. An hour later that is so whenever a workflow landed meanwhile, and at once for a nightly of an older, proven commit. What GitHub refuses stands in `~/crane-release-assets/tags-wanted`, a tag and its commit in a line, for whoever may push it: `lander run` does. A nightly that fails takes its tags away again.

A nightly whose files are finished and whose tags are missing stays in `~/crane-release-assets/builds/<tag>/`, and an ALERT names the two commands: the `git push` that makes the tags, from a clone whose key may, and on the nightly's host

```bash
~/crane-release-assets/tool/bin/crane_release publish nightly-YYYY-MM-DD
```

It reads each file against its sum and publishes both releases as the nightly does. It can be given again at any time.

### Dry runs keep their assets apart

`crane_release nightly --dry-run [--commit=<sha>]` builds and checks exactly as the nightly does, and publishes nothing. No debug file goes to Sentry either: nothing published has a dry run's programs, and every file counts against the project's quota; the log names the files that a nightly would have sent (`sentry.delivery`). It is dated like the nightly of its day, so it keeps its local assets under `~/crane-release-assets/builds/dryrun/` and `symbols/dryrun/`, which each dry run empties first, never in the nightly's `builds/<tag>/` or `symbols/<tag>/` (`tools/release/package.zig` `localDirs`). It holds the window queues of the hosts it builds on as the nightly does, but under its own name, `nightly-dryrun`, with the reason `dryrun/<tag>: a dry run builds here (nothing is published)` and a 4-hour lease (`tools/release/nightly_hold.zig`): it runs outside the systemd unit, so no ExecStopPost releases its holds if it dies, and a lease it outlives is not renewed - the hold lapses and the keeper raises an ALERT. The nightly's and a dry run's holds never release each other. `--tool=<full sha>` has the macOS targets made by the tool of that commit, where otherwise the tool comes from the commit that is built: a change of the release tool makes a published nightly's commit once more, on that nightly's day (the date is in the program), and every file of its archives is compared with the published one.

3a's dry run on 2026-12-07 moved its files over that night's `builds/nightly-2026-12-07` and `symbols/nightly-2026-12-07`: those local copies are the dry run's (commit 30e293db3), not the published nightly's, whose GitHub assets are intact.

### Two builds of one commit

They have the same code and the same data, on whichever hosts they were made. They are not the same bytes: some names differ, and what is computed from them. Each byte in which the dry run of 2026-12-25 differed from the nightly of the same commit, made on two other hosts, was put down to one of these:

| What differs | Where | Why |
| :--- | :--- | :--- |
| `o/<32 hex digits>/`, a directory of Zig's cache | Linux: debug files, member names in `libcrane.a` | A copied directory of headers is named by a hash of its files in the order in which the file system lists them, and ext4 lists them in another order on each host. The names of what is compiled with those headers follow: C files that Zig translates, and C objects |
| The same | macOS: the programs' symbol tables, for the C libraries and the program's own object file | A library of C files is named by a hash that takes each header in the order in which the C files are ready: another one at each compile. Two C files of one name, dav1d's `cpu.c` and `arm/cpu.c`, stand in their library in the order of such hashes, so they can be linked either way round |
| The number in `__anon_<number>`, 10 to 25 constants | Symbol names, on every target | They are in the runtime library that Zig compiles for itself, once for each global cache; the number has the compiler's thread in it |
| `b/<32 hex digits>/builtin.zig` | macOS: the dSYM and `libcrane.a` | The hash has an address in it, which macOS changes from process to process |
| Build ID, UUID, times of object files, code signature, the checksum of the debug file | The programs and their debug files | They are computed from the lines above, or say when |

A program for Linux differs in 24 bytes, its build ID and the checksum. On one host with its caches as they were, the first and the third line stay the same.

### Dry runs take whichever hosts are free

The user decided this on 2026-12-09 ("go 1+2"; lane drain1). Before, a dry run held linux-1 and macos-1.local. On 12-09, snap1's dry run waited about 5 hours behind the nightly and other windows.

- **The Linux host.** `crane-pool.sh dryrun <mirror> --commit <full sha>` queues the dry run as a short window on the Linux pool host where a window queued now starts first, by its keeper's `crane-wq.sh waits`.
  - Only a host that can build the release counts: the release root, the three Sentry files and sentry-cli, the Linux V8 archives, llvm-objcopy 21 and the arm64 emulator. When none can, the command refuses and says what each host lacks.
  - The window runs `tmp/remote/release-dryrun.sh <sha>`, which builds the tool from the commit into `~/crane-release-assets/tool-dryrun` and runs it.
- **The Mac.** With `CRANE_MAC_HOSTS` set (the pool's macOS hosts, which `dryrun` passes), `nightly --dry-run` probes each Mac at its start: the release root writable, the pinned Zig, `sentry-dsn`, both macOS V8 archives, a C compiler, Rosetta 2 (GitHub #494), and its window queue's `waits`.
  - It builds the macOS targets on the ready Mac that no nightly or other dry run holds and whose running window ends first. A tie goes away from the nightly's own Mac.
  - Queued windows do not count: the dry run's hold stops any drain there, so its builds wait only for the running window.
  - When no Mac can take it, the dry run stops at once and names each Mac's reason (`tools/release/nightly_hold.zig` `chooseMac`).
  - It holds only those two hosts, under `nightly-dryrun`.
- **The nightly** builds on the Linux host that is free at 2:00 AM, or is free first: the timer of each starts `tmp/remote/crane-pick.sh`, and one of them starts the nightly on the host that it chose. Its macOS targets are built on macos-1.local (`CRANE_MAC_HOST`); it ignores `CRANE_MAC_HOSTS`.
- **A dry run prepares the release root as the nightly does.** It makes the `zig-lib` and `v8` links and the caches (`tools/release/targets.zig` `prepareRoot`). Until 2026-12-09 a dry run only named them, so the first dry run on a fresh root would have found neither.
- **The hosts that can take one**, set up on 2026-12-09:
  - Linux: linux-1, and linux-2 (root made `/opt/crane`; its Sentry files and sentry-cli were copied from linux-1, host to host, mode 0600).
  - macOS: macos-1.local, and macos-2 (root made `/opt/crane`; its V8 archives and `sentry-dsn` were copied from macos-1.local).
  - A new host needs the same: the release root `sudo install -d -o $USER /opt/crane`, then the files above.

### What a release's symbols say, and what not

The `-symbols` asset says of each address in Crane's own code the function, its file, line and column, and each function that was copied there, with the same of it. A crash report, `crash-symbols` and Sentry ask for nothing else (GitHub #2039).

**It has no types and no variables of Crane's Zig code and of the C libraries.** A debugger shows a release's functions and lines, and stops at them, but nobody can look at a variable there. For that, build the commit in Debug (`zig build crane -j2 -Dstrip-programs=false`). They were nearly half of the file and most of what LLVM held of a release while it was built, and nobody read them. V8's wrapper, which is C++, keeps all of it: with less, clang would say the last name alone of a function that was copied, `New` for `v8::Local<v8::Object>::New`.

What says it: [`tools/llvm_parts/lines.zig`](../tools/llvm_parts/lines.zig) for the Zig code, `linesOnly` in [`src/platform/kit/kit_build.zig`](../src/platform/kit/kit_build.zig) for the C.

### No build machine's path in a published file

Every target is built under the release root (`/opt/crane`: the checkout, Zig's lib directory and the caches, `tools/release/targets.zig` `Root`), so the paths its DWARF records (comp_dir, the line table's directories) and its C sources' `__FILE__` strings name `/opt/crane/...`; Sentry shows them in every symbolicated frame, and the `-symbols` asset is public. `build-target` scans every file of each asset - the program, its symbols, the library - for the build machine's home, its user name and the pool's own directory names (`tools/release/scan.zig` `forbidden`), and refuses an asset that holds one; `crane_release scan <asset>...` runs the same scan by hand. The 2026-12-08 dry run's 12 assets held none, and its crash reports showed `/opt/crane/src/tools/crane.zig`. A build from a home directory, outside the flow, names that home in every frame.

### Which check a crash's panic call stands for: `panic-sites`

A ReleaseSafe crash in Zig's own safety checks often names no check: LLVM tail-merges a function's identical noreturn panic calls, so several checks branch to one call whose DWARF line is 0 (the 12-06 macos-arm64 crash: four branches into one `bl FullPanic.reachedUnreachable`; Zig has no `nomerge` for them, codeberg.org/ziglang/zig/issues/37915; Crane's own checks in `src/base/invariant.zig` avoid it by giving each site a callee of its own). On the release host, `crane_release panic-sites [--dry-run] <tag> <target> <offset>` takes the frame's module offset (a crash report's `instruction_addr`, or a crash log entry's `Frames:` line), unpacks that nightly's program and debug file from `~/crane-release-assets/builds/<tag>/` and `symbols/<tag>/` (a dry run's from `builds/dryrun/<tag>/` and `symbols/dryrun/<tag>/` with `--dry-run`), and prints the frame's block and every branch into it with each branch's source line and inline chain - the candidate checks. It needs LLVM's `llvm-dwarfdump`, `llvm-objdump` and `llvm-symbolizer` on PATH (LLVM 21, as for `llvm-objcopy`).
