//! parse2 (GitHub #651 B3, [rulings parse2-1, parse2-9]): DOMParser and the HTML fragment
//! parsing algorithm build their DOM through the construction site
//! (src/html/parser_construction.zig) as the tree builder parses, not by converting a
//! finished tree. Until the conversion is deleted, the two are held to each other here: the
//! same input through both, every node dumped with its namespace, its attributes in order,
//! its data, its node document, template contents and shadow roots - over every html5lib
//! tree-construction input (a document case through DOMParser's parse, a fragment case
//! through the fragment parsing algorithm with its context element) and a seeded fuzzer.
//! Then the steps whose order the site keeps where the conversion did not, through script.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html = @import("html");
const dom_parser = html.dom_parser;

const Allocator = std.mem.Allocator;

fn onFreshThread(comptime exercise: fn () anyerror!void) !void {
    const Run = struct {
        fn run(failure: *?anyerror) void {
            exercise() catch |err| {
                failure.* = err;
            };
        }
    };
    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&failure});
    thread.join();
    if (failure) |err| return err;
}

fn openPage() !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    return browser;
}

/// Every node under `root`, one line each, with each node's document as the index of the
/// first node it was the document of.
const Dumper = struct {
    allocator: Allocator,
    out: std.ArrayList(u8) = .empty,
    documents: std.ArrayList(*runtime.Instance) = .empty,

    fn deinit(self: *Dumper) void {
        self.out.deinit(self.allocator);
        self.documents.deinit(self.allocator);
    }

    fn documentIndex(self: *Dumper, node: *runtime.Instance) !usize {
        const document = (try interfaces.Node.get_ownerDocument(node)) orelse node;
        for (self.documents.items, 0..) |known, i| if (known == document) return i;
        try self.documents.append(self.allocator, document);
        return self.documents.items.len - 1;
    }

    fn string(self: *Dumper, node: *runtime.Instance, value: runtime.DOMString) !void {
        var owned = value;
        defer owned.deinit(runtime.allocatorOf(node));
        try self.out.print(self.allocator, "{f}", .{std.zig.fmtString(owned.asSlice())});
    }

    fn children(self: *Dumper, parent: *runtime.Instance, depth: usize) anyerror!void {
        var child = try interfaces.Node.get_firstChild(parent);
        while (child) |each| : (child = try interfaces.Node.get_nextSibling(each)) try self.dumpNode(each, depth);
    }

    fn dumpNode(self: *Dumper, instance: *runtime.Instance, depth: usize) anyerror!void {
        for (0..depth) |_| try self.out.appendSlice(self.allocator, "  ");
        const kind = try interfaces.Node.get_nodeType(instance);
        switch (kind) {
            1 => {
                const names = dom.node_creation.elementNames(instance) orelse return error.NoNames;
                try self.out.print(self.allocator, "<{s} {s}", .{ names.namespace orelse "-", names.local_name });
                for (0..dom.element_attributes.count(instance)) |i| {
                    const attribute = dom.element_attributes.at(instance, i) orelse continue;
                    try self.out.print(self.allocator, " {s}:{s}=\"{f}\"", .{ attribute.namespace orelse "", attribute.local_name, std.zig.fmtString(attribute.value) });
                }
                try self.out.print(self.allocator, "> @{d}\n", .{try self.documentIndex(instance)});
                if (instance.stateAs(interfaces.HTMLTemplateElement.State) != null) {
                    for (0..depth + 1) |_| try self.out.appendSlice(self.allocator, "  ");
                    const content = try interfaces.HTMLTemplateElement.get_content(instance);
                    try self.out.print(self.allocator, "content @{d}\n", .{try self.documentIndex(content)});
                    try self.children(content, depth + 2);
                }
                if (dom.shadow_hosts.rootForHost(instance)) |shadow| {
                    for (0..depth + 1) |_| try self.out.appendSlice(self.allocator, "  ");
                    try self.out.print(self.allocator, "#shadow-root @{d}\n", .{try self.documentIndex(shadow)});
                    try self.children(shadow, depth + 2);
                }
            },
            3, 8 => {
                try self.out.appendSlice(self.allocator, if (kind == 3) "\"" else "<!--");
                try self.string(instance, try interfaces.CharacterData.get_data(instance));
                try self.out.print(self.allocator, "{s} @{d}\n", .{ if (kind == 3) "\"" else "-->", try self.documentIndex(instance) });
            },
            7 => {
                try self.out.appendSlice(self.allocator, "<?");
                try self.string(instance, try interfaces.ProcessingInstruction.get_target(instance));
                try self.out.append(self.allocator, ' ');
                try self.string(instance, try interfaces.CharacterData.get_data(instance));
                try self.out.print(self.allocator, "?> @{d}\n", .{try self.documentIndex(instance)});
            },
            10 => {
                try self.out.appendSlice(self.allocator, "<!DOCTYPE ");
                try self.string(instance, try interfaces.DocumentType.get_name(instance));
                try self.out.append(self.allocator, ' ');
                try self.string(instance, try interfaces.DocumentType.get_publicId(instance));
                try self.out.append(self.allocator, ' ');
                try self.string(instance, try interfaces.DocumentType.get_systemId(instance));
                try self.out.print(self.allocator, "> @{d}\n", .{try self.documentIndex(instance)});
            },
            else => try self.out.print(self.allocator, "?{d}\n", .{kind}),
        }
        if (kind == 1) try self.children(instance, depth + 1);
    }
};

const Case = struct { data: []const u8, context: ?[]const u8 = null, scripting: bool = false };

/// One parse through the conversion or the site, dumped (or the error it ended with).
fn build(allocator: Allocator, document: *runtime.Instance, case: Case, use_conversion: bool) ![]u8 {
    const ctx = document.ctx;
    var dumper: Dumper = .{ .allocator = allocator };
    defer dumper.deinit();
    if (case.context) |context_text| {
        var namespace: []const u8 = "http://www.w3.org/1999/xhtml";
        var local_name = context_text;
        if (std.mem.indexOfScalar(u8, context_text, ' ')) |space| {
            namespace = if (std.mem.eql(u8, context_text[0..space], "svg")) "http://www.w3.org/2000/svg" else "http://www.w3.org/1998/Math/MathML";
            local_name = context_text[space + 1 ..];
        }
        const context = try interfaces.Document.call_createElementNS(document, runtime.DOMString.initInterned(namespace), runtime.DOMString.initInterned(local_name), .{ .was_passed = false, .value = undefined });
        defer dom.node_creation.destroyUninserted(context);
        const fragment = dom_parser.parseFragmentWith(ctx.allocator, ctx, case.data, context, .{ .use_conversion = use_conversion }) catch |err| {
            return std.fmt.allocPrint(allocator, "error {s}", .{@errorName(err)});
        };
        defer dom.node_creation.destroyUninserted(fragment);
        try dumper.children(fragment, 0);
    } else {
        const parsed = dom_parser.parseHTML(ctx.allocator, ctx, case.data, .{ .scripting_enabled = case.scripting, .use_conversion = use_conversion }) catch |err| {
            return std.fmt.allocPrint(allocator, "error {s}", .{@errorName(err)});
        };
        defer dom.node_creation.destroyUninserted(parsed);
        try dumper.out.print(allocator, "mode {s} @{d}\n", .{ @tagName(dom.document_internals.getMode(parsed) orelse .no_quirks), try dumper.documentIndex(parsed) });
        try dumper.children(parsed, 0);
    }
    return dumper.out.toOwnedSlice(allocator);
}

const Tally = struct { inputs: usize = 0, differing: usize = 0, leaking: usize = 0, both_keep: usize = 0 };

/// The Browser's live Instance slots and live heap blocks (State blocks and general blocks,
/// the leak report's count): a parse that leaves more than it found kept something.
fn liveInstances(document: *runtime.Instance) usize {
    const engine = runtime.BrowserScope.ofInstance(document).engine.load(.monotonic) orelse return 0;
    return engine.instanceCounts().live + engine.leakReport({}, ignoreLeakLine);
}

fn ignoreLeakLine(_: void, _: runtime.heap.LeakLine) void {}

fn compare(allocator: Allocator, document: *runtime.Instance, case: Case, tally: *Tally) !void {
    tally.inputs += 1;
    // Each build's Instances left alive after it: the site's must be no more than the
    // conversion's. (A parse can leave some to the Browser's end - a parsed document's template
    // contents owner document - which both paths then leave alike.)
    const start = liveInstances(document);
    const old = try build(allocator, document, case, true);
    defer allocator.free(old);
    const middle = liveInstances(document);
    const new = try build(allocator, document, case, false);
    defer allocator.free(new);
    const end = liveInstances(document);
    const kept_old = middle -| start;
    const kept_new = end -| middle;
    if (kept_old != 0 and kept_old == kept_new) tally.both_keep += 1;
    if (kept_new > kept_old) {
        tally.leaking += 1;
        if (tally.leaking <= 3) std.log.err("input \"{f}\" (context {s}): the construction site's build kept {d} Instances alive, the conversion's {d}", .{ std.zig.fmtString(case.data), case.context orelse "(document)", kept_new, kept_old });
    }
    if (std.mem.eql(u8, old, new)) return;
    tally.differing += 1;
    if (tally.differing <= 3) std.log.err("input \"{f}\" (context {s}): the construction site's DOM differs from the conversion's\n--- conversion\n{s}--- site\n{s}", .{ std.zig.fmtString(case.data), case.context orelse "(document)", old, new });
}

const resources = "tests/wpt/html/syntax/parsing/resources/";

fn html5libCases(allocator: Allocator, document: *runtime.Instance, tally: *Tally) !void {
    var dir = try std.Io.Dir.cwd().openDir(testing.io, resources, .{ .iterate = true });
    defer dir.close(testing.io);
    var it = dir.iterate();
    while (try it.next(testing.io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".dat")) continue;
        // Script execution: these cases need a parser that runs scripts.
        if (std.mem.startsWith(u8, entry.name, "scripted_")) continue;
        const text = try dir.readFileAlloc(testing.io, entry.name, allocator, .limited(4 << 20));
        defer allocator.free(text);
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, text, at, "#data\n")) |start| {
            const data_start = start + "#data\n".len;
            const data_end = std.mem.indexOfPos(u8, text, data_start, "\n#errors") orelse break;
            at = data_end;
            const case_end = std.mem.indexOfPos(u8, text, data_end, "\n#data\n") orelse text.len;
            const block = text[data_end..case_end];
            var case: Case = .{ .data = text[data_start..data_end], .scripting = std.mem.indexOf(u8, block, "\n#script-on") != null };
            if (std.mem.indexOf(u8, block, "#document-fragment\n")) |offset| {
                const name_start = offset + "#document-fragment\n".len;
                const name_end = std.mem.indexOfScalarPos(u8, block, name_start, '\n') orelse block.len;
                case.context = block[name_start..name_end];
            }
            try compare(allocator, document, case, tally);
        }
    }
}

fn differentialHtml5lib() !void {
    const browser = try openPage();
    defer browser.deinit();
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    var tally: Tally = .{};
    try html5libCases(testing.allocator, document, &tally);
    if (tally.differing > 0) std.log.err("{d} of {d} html5lib inputs differ", .{ tally.differing, tally.inputs });
    try testing.expect(tally.inputs > 1500);
    try testing.expectEqual(@as(usize, 0), tally.differing);
    try testing.expectEqual(@as(usize, 0), tally.leaking);
}

test "parse2: the construction site builds the conversion's DOM for every html5lib input, document and fragment cases" {
    try onFreshThread(differentialHtml5lib);
}

fn differentialFuzz() !void {
    const browser = try openPage();
    defer browser.deinit();
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    var tally: Tally = .{};
    var prng = std.Random.DefaultPrng.init(0x5eed_0b03);
    const random = prng.random();
    const pieces = fuzz_pieces;
    const contexts = fuzz_contexts;
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    for (0..3000) |_| {
        input.clearRetainingCapacity();
        for (0..random.intRangeAtMost(usize, 1, 16)) |_| try input.appendSlice(testing.allocator, pieces[random.intRangeLessThan(usize, 0, pieces.len)]);
        try compare(testing.allocator, document, .{ .data = input.items, .context = contexts[random.intRangeLessThan(usize, 0, contexts.len)] }, &tally);
    }
    if (tally.differing > 0) std.log.err("{d} of {d} random inputs differ", .{ tally.differing, tally.inputs });
    try testing.expectEqual(@as(usize, 0), tally.differing);
    try testing.expectEqual(@as(usize, 0), tally.leaking);
}

const fuzz_pieces = [_][]const u8{
    "<table>",    "</table>",           "<tr>",       "<td>",        "x",                              " ",        "\n",              "<b>",                         "</b>",       "<i>",                    "</i>",                   "<a href=1>",     "</a>",     "<p>",      "</p>",
    "<div>",      "</div>",             "<template>", "</template>", "<template shadowrootmode=open>", "<svg>",    "</svg>",          "<math>",                      "<mi>",       "<form>",                 "</form>",                "<input>",        "<select>", "<option>", "<script>s</script>",
    "<script>",   "<style>p{}</style>", "<!--c-->",   "<?pi d?>",    "<my-el>",                        "</my-el>", "<button is=x-y>", "<div customelementregistry>", "<frameset>", "<template for=m>",       "<?start name=m?>",       "<?end name=m?>", "&amp;",    "&mdash;",  "<body a=1>",
    "<html b=2>", "<caption>",          "<colgroup>", "<col>",       "<li>",                           "<ul>",     "<h1>",            "<nobr>",                      "<image>",    "<textarea>t</textarea>", "<noscript>n</noscript>",
};

const fuzz_contexts = [_]?[]const u8{ null, "div", "body", "table", "tr", "template", "select", "svg path", "html", "p" };

test "parse2: the construction site builds the conversion's DOM for 3,000 random inputs and contexts" {
    try onFreshThread(differentialFuzz);
}

/// The fuzzer's inputs through one path alone, in a Browser of its own: a heap leak at its
/// end is that path's.
fn onePathFuzz(comptime use_conversion: bool) !void {
    const browser = try openPage();
    defer browser.deinit();
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    var prng = std.Random.DefaultPrng.init(0x5eed_0b03);
    const random = prng.random();
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    var kept: usize = 0;
    for (0..3000) |_| {
        input.clearRetainingCapacity();
        for (0..random.intRangeAtMost(usize, 1, 16)) |_| try input.appendSlice(testing.allocator, fuzz_pieces[random.intRangeLessThan(usize, 0, fuzz_pieces.len)]);
        const context = fuzz_contexts[random.intRangeLessThan(usize, 0, fuzz_contexts.len)];
        const before = liveInstances(document);
        const dump = try build(testing.allocator, document, .{ .data = input.items, .context = context }, use_conversion);
        testing.allocator.free(dump);
        const after = liveInstances(document);
        if (after > before) {
            kept += 1;
            if (kept <= 3) std.log.warn("{s}: input \"{f}\" (context {s}) kept {d} blocks", .{ if (use_conversion) "conversion" else "site", std.zig.fmtString(input.items), context orelse "(document)", after - before });
        }
    }
}

test "parse2: the fuzzer's inputs through the construction site alone leave no heap block at the Browser's end" {
    try onFreshThread(struct {
        fn run() !void {
            return onePathFuzz(false);
        }
    }.run);
}

test "parse2: the fuzzer's inputs through the conversion alone (the reference while it exists)" {
    try onFreshThread(struct {
        fn run() !void {
            return onePathFuzz(true);
        }
    }.run);
}

// =============================================================================
// The steps whose order the site keeps
// =============================================================================

fn scriptResult(script: []const u8, expected: []const u8) !void {
    const browser = try openPage();
    defer browser.deinit();
    const page = browser.current_context.?;
    const result = try page.evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(result);
    try testing.expectEqualStrings(expected, result);
}

fn formOwnerForFosterParentedControl() !void {
    // "In table", a form start tag: inserted, made the form element pointer, popped. The
    // input after it is foster-parented out of the table, and create-an-element step 15
    // associates it with the pointer's form as it is created - not its ancestor.
    try scriptResult(
        \\(() => {
        \\  const d = new DOMParser().parseFromString('<table><form id=f><input id=i></table>', 'text/html');
        \\  const f = d.getElementById('f'), i = d.getElementById('i');
        \\  return [i.form === f, f.elements.length, i.parentNode.localName, f.parentNode.localName].join('|');
        \\})()
    , "true|1|body|table");
}

test "parse2: a foster-parented control is associated with the form element pointer's form at its creation" {
    try onFreshThread(formOwnerForFosterParentedControl);
}

fn declarativeShadowRootContents() !void {
    try scriptResult(
        \\(() => {
        \\  const d = Document.parseHTMLUnsafe('<div id=h><template shadowrootmode=open><span id=s>in</span><b>more</b></template><p>light</p></div>');
        \\  const h = d.getElementById('h');
        \\  const host = document.createElement('div');
        \\  host.setHTMLUnsafe('<section><template shadowrootmode=closed><i>c</i></template>x</section>');
        \\  return [h.shadowRoot.innerHTML, h.innerHTML, h.querySelector('template') === null,
        \\    host.innerHTML, host.firstChild.shadowRoot === null].join('|');
        \\})()
    , "<span id=\"s\">in</span><b>more</b>|<p>light</p>|true|<section>x</section>|true");
}

test "parse2: a declarative shadow root takes its template's contents, and its template never enters the tree" {
    try onFreshThread(declarativeShadowRootContents);
}

fn templateContents() !void {
    try scriptResult(
        \\(() => {
        \\  const d = new DOMParser().parseFromString('<template id=t><td>a</td><template id=n><tr><td>b</td></tr></template></template>', 'text/html');
        \\  const t = d.getElementById('t'), n = t.content.getElementById('n');
        \\  return [t.content.childNodes.length, t.content.firstChild.localName, n.content.firstChild.localName,
        \\    t.content.ownerDocument !== d, n.ownerDocument === t.content.ownerDocument, t.childNodes.length].join('|');
        \\})()
    , "2|td|tr|true|true|0");
}

test "parse2: a template's contents go into its template contents, in the template contents owner document" {
    try onFreshThread(templateContents);
}

fn contextualFragmentScripts() !void {
    try scriptResult(
        \\(() => {
        \\  window.ran = [];
        \\  const r = document.createRange();
        \\  r.selectNodeContents(document.body);
        \\  const f = r.createContextualFragment('<script>ran.push("a")</script><p>x</p><script>ran.push("b")');
        \\  const before = ran.length;
        \\  document.body.appendChild(f);
        \\  const inert = document.createElement('div');
        \\  inert.innerHTML = '<script>ran.push("c")</script>';
        \\  document.body.appendChild(inert);
        \\  return [before, ran.join(',')].join('|');
        \\})()
    , "0|a");
}

test "parse2: createContextualFragment's scripts run when inserted, one the input ended inside never, innerHTML's never" {
    try onFreshThread(contextualFragmentScripts);
}

fn customElementUpgradeInFragment() !void {
    try scriptResult(
        \\(() => {
        \\  const log = [];
        \\  customElements.define('p2-el', class extends HTMLElement {
        \\    constructor() { super(); log.push('ctor:' + (this.parentNode ? this.parentNode.id : 'none')); }
        \\    connectedCallback() { log.push('connected'); }
        \\  });
        \\  const host = document.createElement('div');
        \\  host.id = 'host';
        \\  document.body.appendChild(host);
        \\  host.innerHTML = '<p2-el></p2-el>';
        \\  log.push('returned');
        \\  return log.join(',');
        \\})()
    , "ctor:host,connected,returned");
}

test "parse2: a fragment's custom element is created undefined and upgraded by its reactions after its insertion" {
    try onFreshThread(customElementUpgradeInFragment);
}

fn sanitizerSetHTML() !void {
    try scriptResult(
        \\(() => {
        \\  const div = document.createElement('div');
        \\  div.setHTML('<b onclick="x()">t</b><script>y()</script><i onerror=w()>u</i>v');
        \\  return div.innerHTML;
        \\})()
    , "<b>t</b><i>u</i>v");
}

test "parse2: setHTML's sanitizer drops what it removes before anything is built for it" {
    try onFreshThread(sanitizerSetHTML);
}

fn characterMergesIntoTextBefore() !void {
    // "Insert a character" step 5: the foster-parented "y" goes before the table, where the
    // Text node "x" already is - it is appended to it, not made a node of its own.
    try scriptResult(
        \\(() => {
        \\  const d = new DOMParser().parseFromString('<body>x<table>y<tr><td>z</td></tr>w</table>', 'text/html');
        \\  const b = d.body;
        \\  const div = document.createElement('div');
        \\  div.innerHTML = 'a<table>b</table>';
        \\  return [b.childNodes.length, b.firstChild.data, b.lastChild.localName, div.childNodes.length, div.firstChild.data].join('|');
        \\})()
    , "2|xyw|table|2|ab");
}

test "parse2: a character inserted before a node goes into the Text node already there" {
    try onFreshThread(characterMergesIntoTextBefore);
}

fn templateContextFragment() !void {
    try scriptResult(
        \\(() => {
        \\  customElements.define('p2-tpl', class extends HTMLElement {});
        \\  const t = document.createElement('template');
        \\  t.innerHTML = '<td>a</td><p2-tpl></p2-tpl><tr><td>b</td></tr>';
        \\  const el = t.content.querySelector('p2-tpl');
        \\  return [t.content.childNodes.length, t.content.firstChild.localName, !(el instanceof customElements.get('p2-tpl')),
        \\    t.content.ownerDocument !== document, t.childNodes.length].join('|');
        \\})()
    , "3|td|true|true|0");
}

test "parse2: a fragment parse whose context is a template builds into its contents, in their owner document, with no registry" {
    try onFreshThread(templateContextFragment);
}
