//! Three editors of rich text as they are used (GitHub #1143): Quill 2.0.3, ProseMirror (view 1.45.0, state 1.4.4, model 1.26.0,
//! transform 1.13.1, commands 1.7.3, keymap 1.2.3, history 1.5.3, schema-basic 1.2.5) and Lexical 0.54.0, on a page each with their
//! own packages. A client clicks, types, presses a word twice and a paragraph three times, drags, and clicks with Shift; after each step
//! the editor says what it holds and where its own selection is.
//!
//! Each of them hears `selectionchange` and `beforeinput`, reads the caret back from the page and moves it itself, and ProseMirror asks
//! caretPositionFromPoint() where a press was. So what they make of a click says more than the page's own selection. Chrome for Testing
//! 160.0.8195.19 and Firefox 162 on Linux come to these lines letter for letter (wpt-results/lanes/str652/richtext-evidence/editors/
//! editors-browsers.txt).
//!
//! fixtures/rich-text-editors.tar.gz has the files that the three pages load, as npm has them (quill/dist/quill.js; dist/index.js of the
//! ProseMirror packages, of orderedmap and of rope-sequence; w3c-keyname/index.js; the .prod.js files of Lexical's; signals-core.mjs of
//! @preact/signals-core 1.15.0), each package with its licence: BSD-3-Clause (Quill) and MIT (all others).

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Allocator = std.mem.Allocator;
const events = @import("page_events.zig");
const Fixture = events.Fixture;

/// The packages' files, as pages of a site.
fn unpacked(arena: Allocator, pages: *std.ArrayList(events.Page)) !void {
    var packed_reader: std.Io.Reader = .fixed(@embedFile("fixtures/rich-text-editors.tar.gz"));
    var decompress: std.compress.flate.Decompress = .init(&packed_reader, .gzip, &.{});
    var out: std.Io.Writer.Allocating = .init(arena);
    _ = try decompress.reader.streamRemaining(&out.writer);
    var reader: std.Io.Reader = .fixed(out.written());
    var name: [256]u8 = undefined;
    var link: [256]u8 = undefined;
    var it: std.tar.Iterator = .init(&reader, .{ .file_name_buffer = &name, .link_name_buffer = &link });
    while (try it.next()) |file| {
        if (file.kind != .file) continue;
        var body: std.Io.Writer.Allocating = .init(arena);
        try it.streamRemaining(file, &body.writer);
        try pages.append(arena, .{ try std.fmt.allocPrint(arena, "/{s}", .{file.name}), body.written(), "" });
    }
}

/// Where the bare names in the packages' own imports are.
const imports =
    \\"lexical": "/pkg/lexical/dist/Lexical.prod.js", "@lexical/a11y": "/pkg/@lexical/a11y/dist/LexicalA11y.prod.js",
    \\"@lexical/clipboard": "/pkg/@lexical/clipboard/dist/LexicalClipboard.prod.js", "@lexical/dragon": "/pkg/@lexical/dragon/dist/LexicalDragon.prod.js",
    \\"@lexical/history": "/pkg/@lexical/history/dist/LexicalHistory.prod.js", "@lexical/html": "/pkg/@lexical/html/dist/LexicalHtml.prod.js",
    \\"@lexical/rich-text": "/pkg/@lexical/rich-text/dist/LexicalRichText.prod.js", "@lexical/selection": "/pkg/@lexical/selection/dist/LexicalSelection.prod.js",
    \\"@lexical/utils": "/pkg/@lexical/utils/dist/LexicalUtils.prod.js", "@preact/signals-core": "/pkg/@preact/signals-core/dist/signals-core.js",
    \\"prosemirror-view": "/pkg/prosemirror-view/dist/index.js", "prosemirror-model": "/pkg/prosemirror-model/dist/index.js",
    \\"prosemirror-state": "/pkg/prosemirror-state/dist/index.js", "prosemirror-transform": "/pkg/prosemirror-transform/dist/index.js",
    \\"prosemirror-schema-basic": "/pkg/prosemirror-schema-basic/dist/index.js", "prosemirror-keymap": "/pkg/prosemirror-keymap/dist/index.js",
    \\"prosemirror-commands": "/pkg/prosemirror-commands/dist/index.js", "prosemirror-history": "/pkg/prosemirror-history/dist/index.js",
    \\"orderedmap": "/pkg/orderedmap/dist/index.js", "rope-sequence": "/pkg/rope-sequence/dist/index.js", "w3c-keyname": "/pkg/w3c-keyname/index.js"
;

/// `@lexical/extension/signals` and its like: each is LexicalExtension<Name>.prod.js.
const extension_parts = [_][]const u8{ "Config", "EditorStateExtension", "GetExtensionDependencyFromEditor", "GetExtensionDependency", "GetPeerDependencyFromEditor", "HorizontalRuleExtension", "InitialStateExtension", "LexicalBuilder", "NamedSignals", "NodeSelectionExtension", "NormalizeInlineElementsExtension", "NormalizeTripleClickSelectionExtension", "RootElementExtension", "Signals", "WatchedSignal" };

const head = "<!doctype html><meta charset=utf-8><title>editor</title><style>* { margin: 0 } body { font: 16px/20px monospace } #editor { position: absolute; left: 20px; top: 100px; width: 600px; min-height: 200px; border: 0; outline: 0 } #ruler { position: absolute; top: 700px }</style>";
const ruler = "<span id=ruler>0123456789</span>";
const content = "<p>hello brave new world</p><p>second <strong>bold words</strong> here</p>";

/// told(): what the editor holds, and where its selection is, in its own words. place(): its paragraphs.
const quill_page = "<style>.ql-clipboard { left: -100000px; height: 1px; overflow-y: hidden; position: absolute; top: 50% } .ql-editor { white-space: pre-wrap; word-wrap: break-word; outline: none }</style><div id=editor>" ++ content ++ "</div>" ++ ruler ++
    \\<script src="/pkg/quill/dist/quill.js"></script><script>
    \\const quill = new Quill('#editor'); globalThis.place = () => document.querySelectorAll('.ql-editor > p');
    \\globalThis.told = () => { const s = quill.getSelection(); return JSON.stringify(quill.getContents().ops.map(o => o.attributes ? [o.insert, Object.keys(o.attributes).join()] : o.insert)) + ' at ' + (s ? s.index + (s.length ? '+' + s.length : '') : 'none'); };</script>
;

const prosemirror_page = "<style>.ProseMirror { white-space: pre-wrap; word-wrap: break-word; outline: none }</style><div id=editor></div><div id=content style='display: none'>" ++ content ++ "</div>" ++ ruler ++
    \\<script type=module>
    \\import { EditorState } from 'prosemirror-state'; import { EditorView } from 'prosemirror-view'; import { DOMParser } from 'prosemirror-model'; import { schema } from 'prosemirror-schema-basic';
    \\import { keymap } from 'prosemirror-keymap'; import { baseKeymap, toggleMark } from 'prosemirror-commands'; import { history, undo, redo } from 'prosemirror-history';
    \\const view = new EditorView(document.querySelector('#editor'), { state: EditorState.create({ doc: DOMParser.fromSchema(schema).parse(document.querySelector('#content')), plugins: [history(), keymap({ 'Mod-b': toggleMark(schema.marks.strong), 'Mod-z': undo, 'Mod-y': redo }), keymap(baseKeymap)] }) });
    \\globalThis.place = () => document.querySelectorAll('.ProseMirror > p');
    \\globalThis.told = () => { const s = view.state.selection, out = []; view.state.doc.forEach(p => out.push(p.content.content.map(t => t.marks.length ? [t.text, t.marks.map(m => m.type.name).join()] : t.text))); return JSON.stringify(out) + ' at ' + s.anchor + (s.empty ? '' : '..' + s.head); };</script>
;

const lexical_page = "<div id=editor contenteditable style='white-space: pre-wrap; word-break: break-word'></div>" ++ ruler ++
    \\<script type=module>
    \\import { createEditor, $getRoot, $getSelection, $isRangeSelection, $createParagraphNode, $createTextNode } from 'lexical'; import { registerRichText } from '@lexical/rich-text'; import { registerHistory, createEmptyHistoryState } from '@lexical/history';
    \\const editor = createEditor({ namespace: 'probe', onError: e => { globalThis.wrong = String(e); throw e; } }); editor.setRootElement(document.querySelector('#editor')); registerRichText(editor); registerHistory(editor, createEmptyHistoryState(), 300);
    \\editor.update(() => { const root = $getRoot(); root.clear(); const one = $createParagraphNode().append($createTextNode('hello brave new world')), bold = $createTextNode('bold words').toggleFormat('bold'); root.append(one, $createParagraphNode().append($createTextNode('second '), bold, $createTextNode(' here'))); }, { discrete: true });
    \\globalThis.place = () => document.querySelectorAll('#editor > p');
    \\globalThis.told = () => editor.getEditorState().read(() => { const s = $getSelection(); const at = p => JSON.stringify(p.getNode().getTextContent().slice(0, 8)) + ':' + p.offset; return JSON.stringify($getRoot().getChildren().map(p => p.getChildren().map(t => t.getFormat && t.getFormat() ? [t.getTextContent(), t.getFormat()] : t.getTextContent()))) + ' at ' + ($isRangeSelection(s) ? at(s.anchor) + (s.isCollapsed() ? '' : '..' + at(s.focus)) : 'none') + (globalThis.wrong ? ' WRONG ' + wrong : ''); });</script>
;

/// What the user does: at a letter of a paragraph, and which key is pressed then.
const Step = struct {
    paragraph: u8 = 0,
    at: ?f64 = null,
    presses: u8 = 1,
    to: ?f64 = null,
    shift: ?f64 = null,
    keys: []const u8 = "",
};

const steps = [_]Step{
    .{},
    .{ .at = 8.3 },
    .{ .keys = "X" },
    .{ .paragraph = 1, .at = 40 },
    .{ .keys = "Y" },
    .{ .at = 0.2, .keys = "Z" },
    .{ .at = 9.3, .presses = 2 },
    .{ .keys = "W" },
    .{ .paragraph = 1, .at = 9.3, .presses = 3 },
    .{ .keys = "V" },
    .{ .at = 1.3, .to = 5.3 },
    .{ .keys = "U" },
    .{ .at = 1.2, .shift = 6.2 },
    .{ .keys = "T" },
    .{ .paragraph = 1, .at = 0.8, .keys = "SR" },
};

const quill_lines = [steps.len][]const u8{
    \\["hello brave new world\nsecond ",["bold words","bold"]," here\n"] at none
    ,
    \\["hello brave new world\nsecond ",["bold words","bold"]," here\n"] at 8
    ,
    \\["hello brXave new world\nsecond ",["bold words","bold"]," here\n"] at 9
    ,
    \\["hello brXave new world\nsecond ",["bold words","bold"]," here\n"] at 45
    ,
    \\["hello brXave new world\nsecond ",["bold words","bold"]," hereY\n"] at 46
    ,
    \\["Zhello brXave new world\nsecond ",["bold words","bold"]," hereY\n"] at 1
    ,
    \\["Zhello brXave new world\nsecond ",["bold words","bold"]," hereY\n"] at 7+6
    ,
    \\["Zhello W new world\nsecond ",["bold words","bold"]," hereY\n"] at 8
    ,
    \\["Zhello W new world\nsecond ",["bold words","bold"]," hereY\n"] at 19+23
    ,
    \\["Zhello W new world\nV\n"] at 20
    ,
    \\["Zhello W new world\nV\n"] at 1+4
    ,
    \\["ZUo W new world\nV\n"] at 2
    ,
    \\["ZUo W new world\nV\n"] at 1+5
    ,
    \\["ZTnew world\nV\n"] at 2
    ,
    \\["ZTnew world\nVSR\n"] at 15
    ,
};

const prosemirror_lines = [steps.len][]const u8{
    \\[["hello brave new world"],["second ",["bold words","strong"]," here"]] at 1
    ,
    \\[["hello brave new world"],["second ",["bold words","strong"]," here"]] at 9
    ,
    \\[["hello brXave new world"],["second ",["bold words","strong"]," here"]] at 10
    ,
    \\[["hello brXave new world"],["second ",["bold words","strong"]," here"]] at 47
    ,
    \\[["hello brXave new world"],["second ",["bold words","strong"]," hereY"]] at 48
    ,
    \\[["Zhello brXave new world"],["second ",["bold words","strong"]," hereY"]] at 2
    ,
    \\[["Zhello brXave new world"],["second ",["bold words","strong"]," hereY"]] at 8..14
    ,
    \\[["Zhello W new world"],["second ",["bold words","strong"]," hereY"]] at 9
    ,
    \\[["Zhello W new world"],["second ",["bold words","strong"]," hereY"]] at 21..44
    ,
    \\[["Zhello W new world"],["V"]] at 22
    ,
    \\[["Zhello W new world"],["V"]] at 2..6
    ,
    \\[["ZUo W new world"],["V"]] at 3
    ,
    \\[["ZUo W new world"],["V"]] at 2..7
    ,
    \\[["ZTnew world"],["V"]] at 3
    ,
    \\[["ZTnew world"],["VSR"]] at 17
    ,
};

const lexical_lines = [steps.len][]const u8{
    \\[["hello brave new world"],["second ",["bold words",1]," here"]] at none
    ,
    \\[["hello brave new world"],["second ",["bold words",1]," here"]] at "hello br":8
    ,
    \\[["hello brXave new world"],["second ",["bold words",1]," here"]] at "hello br":9
    ,
    \\[["hello brXave new world"],["second ",["bold words",1]," here"]] at " here":5
    ,
    \\[["hello brXave new world"],["second ",["bold words",1]," hereY"]] at " hereY":6
    ,
    \\[["Zhello brXave new world"],["second ",["bold words",1]," hereY"]] at "Zhello b":1
    ,
    \\[["Zhello brXave new world"],["second ",["bold words",1]," hereY"]] at "Zhello b":7.."Zhello b":13
    ,
    \\[["Zhello W new world"],["second ",["bold words",1]," hereY"]] at "Zhello W":8
    ,
    \\[["Zhello W new world"],["second ",["bold words",1]," hereY"]] at "second ":0.." hereY":6
    ,
    \\[["Zhello W new world"],["V"]] at "V":1
    ,
    \\[["Zhello W new world"],["V"]] at "Zhello W":1.."Zhello W":5
    ,
    \\[["ZUo W new world"],["V"]] at "ZUo W ne":2
    ,
    \\[["ZUo W new world"],["V"]] at "ZUo W ne":1.."ZUo W ne":6
    ,
    \\[["ZTnew world"],["V"]] at "ZTnew wo":2
    ,
    \\[["ZTnew world"],["VSR"]] at "VSR":3
    ,
};

const Hand = struct {
    f: *Fixture,
    letter: f64,

    fn mouse(self: *Hand, comptime kind: []const u8, x: f64, y: f64, count: u8, modifiers: u8) !void {
        const held = std.mem.eql(u8, kind, "mousePressed") or (std.mem.eql(u8, kind, "mouseMoved") and count != 0);
        _ = try self.f.call("Input.dispatchMouseEvent", try std.fmt.allocPrint(self.f.arena_state.allocator(), "{{\"type\":\"" ++ kind ++ "\",\"x\":{d},\"y\":{d},\"button\":\"{s}\",\"buttons\":{d},\"clickCount\":{d},\"modifiers\":{d}}}", .{ x, y, if (count == 0) "none" else "left", @intFromBool(held), if (std.mem.eql(u8, kind, "mouseMoved")) 0 else count, modifiers }));
    }

    fn does(self: *Hand, step: Step) !void {
        if (step.at) |at| {
            const arena = self.f.arena_state.allocator();
            const corner = try self.f.evaluate(try std.fmt.allocPrint(arena, "(r => r.x + ' ' + r.y)(place()[{d}].getBoundingClientRect())", .{step.paragraph}));
            var parts = std.mem.splitScalar(u8, corner, ' ');
            const left = try std.fmt.parseFloat(f64, parts.next().?);
            const y = try std.fmt.parseFloat(f64, parts.next().?) + 10;
            const x = left + at * self.letter;
            try self.mouse("mouseMoved", x, y, 0, 0);
            for (1..step.presses + 1) |n| {
                const count: u8 = @intCast(n);
                try self.mouse("mousePressed", x, y, count, 0);
                const to = if (n == step.presses) step.to else null;
                if (to) |column| {
                    try self.mouse("mouseMoved", (x + left + column * self.letter) / 2, y, 1, 0);
                    try self.mouse("mouseMoved", left + column * self.letter, y, 1, 0);
                }
                try self.mouse("mouseReleased", if (to) |column| left + column * self.letter else x, y, count, 0);
            }
            if (step.shift) |column| {
                try self.mouse("mouseMoved", left + column * self.letter, y, 0, 8);
                try self.mouse("mousePressed", left + column * self.letter, y, 1, 8);
                try self.mouse("mouseReleased", left + column * self.letter, y, 1, 8);
            }
        }
        for (step.keys) |key| for ([_][]const u8{ "keyDown", "keyUp" }) |kind| {
            _ = try self.f.call("Input.dispatchKeyEvent", try std.fmt.allocPrint(self.f.arena_state.allocator(), "{{\"type\":\"{s}\",\"key\":\"{c}\",\"code\":\"Key{c}\",\"windowsVirtualKeyCode\":{d}{s}}}", .{ kind, key, key, key, if (kind.len == "keyDown".len) try std.fmt.allocPrint(self.f.arena_state.allocator(), ",\"text\":\"{c}\"", .{key}) else "" }));
        };
    }

    /// The editor comes to `line`, once it has heard what the page tells it of.
    fn expect(self: *Hand, line: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        var told: []const u8 = "";
        while (waiting.on("the editor to take the step")) {
            told = try self.f.evaluate("told()");
            if (std.mem.eql(u8, told, line)) return;
            std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        try testing.expectEqualStrings(line, told);
    }
};

fn edits(comptime name: []const u8, body: []const u8, lines: *const [steps.len][]const u8) !void {
    if (comptime @import("platform").capabilities.layout == .unsupported) return error.SkipZigTest;
    var pages_arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pages_arena.deinit();
    const arena = pages_arena.allocator();
    var pages: std.ArrayList(events.Page) = .empty;
    try unpacked(arena, &pages);
    var map: std.Io.Writer.Allocating = .init(arena);
    try map.writer.writeAll("<script type=importmap>{ \"imports\": { " ++ imports);
    for (extension_parts) |part| try map.writer.print(", \"@lexical/extension/{s}\": \"/pkg/@lexical/extension/dist/LexicalExtension{s}.prod.js\", \"@lexical/extension/{c}{s}\": \"/pkg/@lexical/extension/dist/LexicalExtension{s}.prod.js\"", .{ part, part, std.ascii.toLower(part[0]), part[1..], part });
    try map.writer.writeAll(" } }</script>");
    try pages.append(arena, .{ "/" ++ name, try std.mem.concat(arena, u8, &.{ head, map.written(), body }), "" });
    var f: Fixture = .{};
    try f.start(.{}, pages.items);
    defer f.stop();
    try f.enable();
    try f.navigate("/" ++ name);
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the editor to start")) {
        if (std.mem.eql(u8, try f.evaluate("typeof told"), "function")) break;
        std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    var hand: Hand = .{ .f = &f, .letter = try std.fmt.parseFloat(f64, try f.evaluate("String(ruler.getBoundingClientRect().width / 10)")) };
    for (steps, lines, 1..) |step, line, n| {
        errdefer std.debug.print("step {d} in " ++ name ++ "\n", .{n});
        try hand.does(step);
        try hand.expect(line);
    }
}

test "a user's clicks and letters in Quill" {
    try edits("quill", quill_page, &quill_lines);
}

test "a user's clicks and letters in ProseMirror" {
    try edits("prosemirror", prosemirror_page, &prosemirror_lines);
}

test "a user's clicks and letters in Lexical" {
    try edits("lexical", lexical_page, &lexical_lines);
}
