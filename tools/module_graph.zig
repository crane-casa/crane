//! For build.zig and the build files that it imports: what each program of a build is made
//! of, by numbers.
//!
//! There are about 1,500 modules for each platform, with 90,000 imports between them. A walk
//! by the modules' own tables asks a hash map about every import, and the build file asks
//! something of every module of every program: those walks were half of the 12 to 20 s that
//! each new configuration took (GitHub #1826). A build file runs unoptimized.

const std = @import("std");
const Module = std.Build.Module;

/// Made when every module that it is asked about has its imports. A module gets its number
/// when a walk first meets it.
pub const ModuleGraph = struct {
    gpa: std.mem.Allocator,
    numbers: std.AutoHashMapUnmanaged(*Module, u32) = .empty,
    modules: std.ArrayList(*Module) = .empty,
    imports: std.ArrayList([]const u32) = .empty,
    /// The walk that met each module last, and the number of this one.
    met: std.ArrayList(u32) = .empty,
    walk: u32 = 0,
    /// The answers so far, by root: a program is asked about more than once.
    answers: std.AutoHashMapUnmanaged(*Module, []const *Module) = .empty,

    /// `root` and all that it imports, and what those import, each once and in the build
    /// system's order: the module, then what it imports, then what those import.
    pub fn of(graph: *ModuleGraph, root: *Module) []const *Module {
        if (graph.answers.get(root)) |known| return known;
        const gpa = graph.gpa;
        const start = graph.number(root);
        graph.walk += 1;
        graph.met.items[start] = graph.walk;
        var met: std.ArrayList(u32) = .empty;
        defer met.deinit(gpa);
        met.append(gpa, start) catch @panic("OOM");
        var at: usize = 0;
        while (at < met.items.len) : (at += 1) {
            for (graph.importsOf(met.items[at])) |imported| if (graph.met.items[imported] != graph.walk) {
                graph.met.items[imported] = graph.walk;
                met.append(gpa, imported) catch @panic("OOM");
            };
        }
        const found = gpa.alloc(*Module, met.items.len) catch @panic("OOM");
        for (found, met.items) |*module, n| module.* = graph.modules.items[n];
        graph.answers.put(gpa, root, found) catch @panic("OOM");
        return found;
    }

    /// The module of the program of root module `root` whose own root file is
    /// `sub_path` (relative to the build root); null when none is.
    pub fn moduleAt(graph: *ModuleGraph, root: *Module, sub_path: []const u8) ?*Module {
        for (graph.of(root)) |module| {
            const source = module.root_source_file orelse continue;
            if (source == .src_path and std.mem.eql(u8, source.src_path.sub_path, sub_path)) return module;
        }
        return null;
    }

    fn number(graph: *ModuleGraph, module: *Module) u32 {
        const entry = graph.numbers.getOrPut(graph.gpa, module) catch @panic("OOM");
        if (!entry.found_existing) {
            entry.value_ptr.* = @intCast(graph.modules.items.len);
            graph.modules.append(graph.gpa, module) catch @panic("OOM");
            graph.imports.append(graph.gpa, &.{}) catch @panic("OOM");
            graph.met.append(graph.gpa, 0) catch @panic("OOM");
        }
        return entry.value_ptr.*;
    }

    fn importsOf(graph: *ModuleGraph, at: u32) []const u32 {
        const module = graph.modules.items[at];
        if (graph.imports.items[at].len != module.import_table.count()) {
            const numbers = graph.gpa.alloc(u32, module.import_table.count()) catch @panic("OOM");
            for (module.import_table.values(), numbers) |imported, *n| n.* = graph.number(imported);
            graph.imports.items[at] = numbers;
        }
        return graph.imports.items[at];
    }
};
