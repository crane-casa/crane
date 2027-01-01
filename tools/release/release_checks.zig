//! What a release's steps ask of a host (tools/release/steps.zig `Work.hosts`
//! and `Work.check`; GitHub #1506): shell scripts, for this host or another one
//! over ssh, and what their answers mean.
//!
//! A script says a line for each thing that it looks at, "ok <what>" or
//! "not <what>: <why>", and nobody takes silence for "ok": `problems` names
//! what was not said, so a script that ended half way passes nothing.
//!
//! std only. tools/release/main.zig runs them.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// What keeps `out`, a script's answer, from passing: each "not" line, and each
/// of `wanted` that has no "ok" line. None: it passes.
pub fn problems(a: Allocator, out: []const u8, wanted: []const []const u8) ![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (wanted) |what| {
        const ok = try std.fmt.allocPrint(a, "ok {s}", .{what});
        const not = try std.fmt.allocPrint(a, "not {s}", .{what});
        var said = false;
        var lines = std.mem.splitScalar(u8, out, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, " \r");
            if (std.mem.eql(u8, line, ok)) said = true;
            if (std.mem.startsWith(u8, line, not) and (line.len == not.len or line[not.len] == ':')) {
                said = true;
                try found.append(a, line["not ".len..]);
            }
        }
        if (!said) try found.append(a, try std.fmt.allocPrint(a, "{s}: no answer", .{what}));
    }
    return found.toOwnedSlice(a);
}

// ---- the engine's startup data --------------------------------------------

/// What is wrong with the engine's startup data in `held`, a program or a library that was made: it has to be, byte for byte, the file that the
/// same build's generator wrote once more (`anew`). Two that differ are a build that cannot be repeated (GitHub #2621). Null: nothing is.
pub fn startupDataProblem(held: []const u8, anew: []const u8) ?[]const u8 {
    if (anew.len < least_startup_data) return "the generator wrote no startup data, or next to none";
    return if (std.mem.find(u8, held, anew) == null) "its startup data is not what the same generator writes when it runs again: this build cannot be repeated" else null;
}

/// Startup data is some 650 KB; an empty file would be found in every program.
const least_startup_data = 100_000;

// ---- the engine's archives ------------------------------------------------

/// An archive as GitHub has it: its target, and the sum of its tarball.
pub const Archive = struct { target: []const u8, sum: []const u8 };

/// Whether each target's archives are whole here, and the published ones: the
/// tarball that they came from has the published sum, the unpacked list of sums
/// is the tarball's, and every file has its own.
pub fn engineScript(a: Allocator, engine: []const u8, archives: []const Archive) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a,
        \\sum() { if command -v sha256sum > /dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
        \\
    );
    try out.print(a, "cd \"$HOME/crane-release-assets/v8/{s}\" || exit 1\n", .{engine});
    try out.appendSlice(a,
        \\one() {
        \\  t=$2-$1-static; f=tarballs/$t.tar.gz
        \\  [ -f "$f" ] || { echo "not $1: no $f here"; return; }
        \\  [ "$(sum "$f" | cut -d ' ' -f 1)" = "$3" ] || { echo "not $1: $f is not the published one"; return; }
        \\  [ "$(tar -xzOf "$f" "$t/SHA256SUMS" | sum | cut -d ' ' -f 1)" = "$(sum < "$1-static/SHA256SUMS" | cut -d ' ' -f 1)" ] || { echo "not $1: $1-static is not what $f has"; return; }
        \\  (cd "$1-static" && sum -c SHA256SUMS > /dev/null 2>&1) || { echo "not $1: a file of $1-static does not have its sum"; return; }
        \\  echo "ok $1"
        \\}
        \\
    );
    for (archives) |x| try out.print(a, "one {s} v8-{s} {s}\n", .{ x.target, engine, x.sum });
    return out.toOwnedSlice(a);
}

/// The sum of each target's static archive in what `gh release view --json
/// assets` said, a line "<name> sha256:<sum>" for each file. error.NoArchive
/// when one is not published.
pub fn publishedArchives(a: Allocator, engine: []const u8, target_names: []const []const u8, listed: []const u8) ![]const Archive {
    const found = try a.alloc(Archive, target_names.len);
    for (target_names, found) |target, *x| {
        const name = try std.fmt.allocPrint(a, "v8-{s}-{s}-static.tar.gz sha256:", .{ engine, target });
        x.* = .{ .target = target, .sum = "" };
        var lines = std.mem.splitScalar(u8, listed, '\n');
        while (lines.next()) |line| if (std.mem.startsWith(u8, line, name)) {
            x.sum = std.mem.trim(u8, line[name.len..], " \r");
        };
        if (x.sum.len != 64) return error.NoArchive;
    }
    return found;
}

// ---- what was published ---------------------------------------------------

pub const Version = struct {
    /// "9.8.7"
    version: []const u8,
    /// The first nine digits of its commit.
    short: []const u8,
    /// The release before it, "9.8.6": what it kept in a profile has to be there
    /// for this one, and after it for the older one again.
    previous: ?[]const u8,
};

pub const Linux = enum {
    /// An empty container, whose packages are the script's to install.
    container,
    /// A home directory of its own, on a host that did not build the release
    /// and has a C compiler, pkg-config and Python.
    home,
};

pub fn linuxScript(a: Allocator, where: Linux, v: Version) ![]const u8 {
    return switch (where) {
        .container => fill(a, container_packages ++ common ++ linux_only, v),
        .home => fill(a, own_home ++ common ++ linux_only, v),
    };
}

/// The empty container's: Ubuntu 20.04 for x86-64 and arm64, which has the
/// oldest glibc that a release runs with (targets.glibc_floor).
pub const image = "docker.io/library/ubuntu@sha256:8feb4d8ca5354def3d8fce243717141ce31e2c428701f6682bd2fafe15388214";

/// Runs `script`, one word of the shell already, in a container of `image`. An
/// image that this host did not have goes again.
pub fn inContainer(a: Allocator, script: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a,
        \\run=$(command -v podman || command -v docker) || exit 1
        \\before=$("$run" images -a -q --no-trunc); i={s}
        \\"$run" run --rm "$i" bash -c {s}
        \\id=$("$run" image inspect --format '{{{{.Id}}}}' "$i"); case "$before" in *"$id"*) ;; *) "$run" rmi "$id" > /dev/null 2>&1;; esac
        \\
    , .{ image, script });
}

/// On a Mac that did not build it, in a home directory of its own.
pub fn macScript(a: Allocator, v: Version) ![]const u8 {
    return fill(a, own_home ++ common ++ mac_only, v);
}

/// What the script of each says "ok" to, when all is right.
pub fn linuxAnswers(v: Version) []const []const u8 {
    const own = [_][]const u8{ "install", "version", "page", "files", "library", "newest" };
    return if (v.previous == null) &own else &(own ++ [_][]const u8{ "update", "profile", "back" });
}

pub const mac_answers = [_][]const u8{ "install", "version", "page", "library", "signature", "notarized" };

fn fill(a: Allocator, text: []const u8, v: Version) ![]const u8 {
    var out = try std.mem.replaceOwned(u8, a, text, "@VERSION@", v.version);
    out = try std.mem.replaceOwned(u8, a, out, "@SHORT@", v.short);
    return std.mem.replaceOwned(u8, a, out, "@PREVIOUS@", v.previous orelse "");
}

const own_home =
    \\export HOME=$(mktemp -d) || exit 1
    \\trap 'rm -rf "$HOME"' EXIT
    \\
;

const container_packages =
    \\export DEBIAN_FRONTEND=noninteractive; apt-get update -qq > /dev/null 2>&1; apt-get install -y -qq curl ca-certificates gcc libc6-dev pkg-config python3 > /dev/null 2>&1
    \\
;

const common =
    \\set -o pipefail; v=@VERSION@; crane=$HOME/.local/bin/crane; cd "$HOME" || exit 1
    \\ok() { echo "ok $1"; }
    \\not() { echo "not $1: $(printf '%s' "$2" | tr '\n' ' ' | cut -c 1-300)"; }
    \\install() { curl -fsSL https://crane.casa/install | bash -s -- --components=cli,lib,symbols --crash-reports=off "$@" 2>&1; }
    \\said=$(install --version "v$v") && ok install || not install "$said"
    \\said=$("$crane" --version 2>&1); [ "$said" = "crane $v (@SHORT@)" ] && ok version || not version "$said"
    \\# Prints what the page logs, and ends when it has seen what it waits for.
    \\page() { : > "$HOME/page.log"; "$crane" "$@" --remote-debugging-port=0 --mcp-port=0 > "$HOME/page.log" 2>&1 & p=$!; n=0; while [ $n -lt 150 ] && ! grep -q "$want" "$HOME/page.log"; do sleep 0.2; n=$((n + 1)); done; kill -INT $p 2> /dev/null; wait $p 2> /dev/null; grep "$want" "$HOME/page.log" | head -1; }
    \\want='ran 42'; said=$(page 'data:text/html,<script>console.log("ran", 6*7)</script>'); [ -n "$said" ] && ok page || not page "$(tail -5 "$HOME/page.log")"
    \\# The program of docs/embedding.md, as a reader has it: the version's own.
    \\example() { curl -fsSL -o "$HOME/main.c" "https://raw.githubusercontent.com/crane-casa/crane/v$v/examples/c-consumer/main.c" 2>&1 && cc "$HOME/main.c" "$@" -o "$HOME/main" 2>&1 && "$HOME/main" 2>&1; }
    \\library() { case "$1" in *"libcrane $v"*'ran 42'*) ok library;; *) not library "$1";; esac; }
    \\
;

const linux_only =
    \\d=https://github.com/crane-casa/crane/releases/download
    \\files() { mkdir -p "$2" && cd "$2" && curl -fsSLO "$d/$1/SHA256SUMS.txt" && for f in $(sed 's/.* [ *]*//' SHA256SUMS.txt); do curl -fsSLO "$d/$1/$f" || return 1; done && sha256sum -c SHA256SUMS.txt; }
    \\said=$(files "v$v" "$HOME/program" 2>&1 && files "libcrane-v$v" "$HOME/library" 2>&1) && ok files || not files "$said"
    \\export PKG_CONFIG_PATH=$HOME/.crane/release/current/lib/pkgconfig
    \\library "$(example $(pkg-config --cflags --libs crane))"
    \\said=$(install) && [ "$("$crane" --version)" = "crane $v (@SHORT@)" ] && ok newest || not newest "without --version the installer gives $("$crane" --version)"
    \\previous=@PREVIOUS@; [ -n "$previous" ] || exit 0
    \\mkdir -p "$HOME/site"; cat > "$HOME/site/page.html" <<'PAGE'
    \\<!doctype html><script>
    \\(async () => {
    \\  const db = await new Promise((yes, no) => { const r = indexedDB.open('d', 1); r.onupgradeneeded = () => r.result.createObjectStore('s'); r.onsuccess = () => yes(r.result); r.onerror = () => no(r.error); });
    \\  const cache = await caches.open('c');
    \\  if (location.search === '?write') {
    \\    localStorage.k = 'local'; document.cookie = 'k=cookie; max-age=86400';
    \\    await new Promise((yes, no) => { const t = db.transaction('s', 'readwrite'); t.objectStore('s').put('indexed', 'k'); t.oncomplete = yes; t.onabort = () => no(t.error); });
    \\    await cache.put('/k', new Response('cached'));
    \\    return console.log('profile: written');
    \\  }
    \\  const indexed = await new Promise((yes, no) => { const r = db.transaction('s').objectStore('s').get('k'); r.onsuccess = () => yes(r.result); r.onerror = () => no(r.error); });
    \\  const kept = await cache.match('/k');
    \\  console.log('profile: ' + [localStorage.k, document.cookie, indexed, kept && await kept.text()].join(' '));
    \\})().catch(e => console.log('profile: failed ' + e));
    \\</script>
    \\PAGE
    \\(cd "$HOME/site" && exec python3 -u -m http.server --bind 127.0.0.1 0 > "$HOME/server.log" 2>&1) & s=$!
    \\n=0; while [ $n -lt 50 ] && ! grep -q ' port ' "$HOME/server.log"; do sleep 0.2; n=$((n + 1)); done
    \\site=http://localhost:$(sed -n 's/.* port \([0-9]*\).*/\1/p' "$HOME/server.log" | head -1)/page.html
    \\rm -rf "$HOME/.crane" "$HOME/.local"; want='profile: '; kept='local k=cookie indexed cached'
    \\said=$(install --version "v$previous") && said=$(page --user-data-dir="$HOME/profile" "$site?write")
    \\case "$said" in *written*) ;; *) not profile "v$previous wrote: $said";; esac
    \\said=$(install); [ "$("$crane" --version)" = "crane $v (@SHORT@)" ] && ok update || not update "$("$crane" --version) $said"
    \\said=$(page --user-data-dir="$HOME/profile" "$site"); case "$said" in *"$kept"*) ok profile;; *) not profile "$said";; esac
    \\said=$(install --rollback); case "$("$crane" --version)" in "crane $previous ("*) said=$(page --user-data-dir="$HOME/profile" "$site");; esac
    \\case "$said" in *"$kept"*) ok back;; *) not back "$said";; esac
    \\kill $s
    \\
;

const mac_only =
    \\r=$HOME/.crane/release/current; library "$(example "-I$r/include" "$r/lib/libcrane.a" $(cat "$r/lib/crane-link.txt"))"
    \\b=$r/bin/crane
    \\said=$(codesign --verify --strict --verbose=2 "$b" 2>&1) && ok signature || not signature "$said"
    \\said=$(spctl -a -vv -t open --context context:primary-signature "$b" 2>&1); case "$said" in *accepted*'source=Notarized Developer ID'*) ok notarized;; *) not notarized "$said";; esac
    \\
;
