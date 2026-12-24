//! The undo and redo commands: recording each editing command's primitive
//! DOM changes into an undo step, and replaying the steps.
//!
//! The Editing spec defines neither command ("Action: As defined by the
//! UndoManager specification", specs/w3c/execCommand.md "The undo command" -
//! a draft no browser ships), so the browsers decide (golden rule 2). Blink
//! and Gecko both undo a command's own primitives, not a diff of the tree:
//!
//! - Blink: an UndoStep per command holds SimpleEditCommands
//!   (InsertNodeBeforeCommand / AppendNodeCommand, RemoveNodeCommand,
//!   SplitTextNodeCommand, InsertIntoTextNodeCommand,
//!   DeleteFromTextNodeCommand, SetNodeAttributeCommand) with the starting
//!   and ending selections; UndoStep::Unapply runs each command's DoUnapply
//!   in reverse and restores the starting selection, Reapply runs DoReapply
//!   in order and restores the ending one, and each primitive checks its own
//!   preconditions - a node whose parent is gone or no longer editable is
//!   left alone (third_party/blink/renderer/core/editing/commands/
//!   undo_step.cc, remove_node_command.cc, insert_node_before_command.cc,
//!   append_node_command.cc, insert_into_text_node_command.cc,
//!   delete_from_text_node_command.cc, set_node_attribute_command.cc;
//!   chromium main 2026-11, BSD-3 - reproduced, not copied).
//! - Gecko: an EditAggregateTransaction per action of CreateElement /
//!   DeleteNode / InsertText / DeleteText / ChangeAttribute transactions
//!   (editor/libeditor, the same model).
//!
//! WPT pins the primitive model: undoing insertParagraph after script moved
//! one of the split blocks still joins the text back into the left block
//! (editing/other/undo-insertparagraph-after-moving-split-nodes.html), and
//! redoing insertLineBreak after script appended a child appends the line
//! breaks after it (editing/run/undo-redo-after-mutation.html) - Chrome 157,
//! Firefox 160 and Safari 27.2 pass both (wpt.fyi 2358bd4835). A mutation by
//! script outside editing leaves the history alone, as in all three.
//!
//! Recording: every DOM change an editing command makes goes through one of
//! common.Edit's primitives (or the attribute and style writers that find
//! the recording step through the node's document), and each primitive
//! appends its record to the command's step (`Edit.step`). The step - its
//! memory and its node holds - is html_core's (editing/history.zig).
//!
//! The typing commands (insertText, delete, forwardDelete, insertLineBreak,
//! insertParagraph, from a key or from script) merge into the last step while
//! it is still open for typing, as Blink's TypingCommand does
//! (TypingCommand::InsertText, DeleteKeyPressed, ... -
//! LastTypingCommandIfStillOpenForTyping): open until any other command, an
//! undo or redo, or a selection change since the step ended.
//!
//! The user's edits of a field, an input or a text area, are steps of the same
//! list (`recordField`; GitHub #1034), as in Blink and WebKit, whose fields have
//! their text in nodes and undo by the same primitives; Gecko has a list for each
//! field. So an undo takes back the last edit of the page, wherever the focus is.
//! Where Chrome and Firefox differ it is Firefox's for one thing: a script that
//! writes another value ends the history of the field. In Chrome the steps stay,
//! change nodes that the field no longer has - the page hears of a historyUndo that
//! alters nothing - and a redo puts what was typed into the script's text.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html_core = @import("html_core");
const common = @import("common.zig");

const user_input = @import("../user_input.zig");
const form_associated = @import("../form_associated.zig");
const history = html_core.editing.history;
const EditorState = html_core.editing.state.EditorState;
const Instance = runtime.Instance;
const DOMString = runtime.DOMString;
const Edit = common.Edit;

/// `document`'s undo history, made with its editor state on first use.
fn stackOf(document: *Instance, allocator: std.mem.Allocator) !*history.UndoStack {
    const state = try html_core.editing.executor.editorStateOf(allocator, @ptrCast(document));
    return &state.undo_stack;
}

/// `document`'s undo history if its editor state exists.
fn existingStackOf(document: *Instance) ?*history.UndoStack {
    const pointer = dom.document_internals.editorState(@ptrCast(@alignCast(document))) orelse return null;
    const state: *EditorState = @ptrCast(@alignCast(pointer));
    return &state.undo_stack;
}

// ============================================================================
// Recording
// ============================================================================

/// The step a mutation of `node` records into: its document's recording
/// step while an editing command runs, else null. For the writers that
/// have no Edit (common.setAttribute, the style writers).
pub fn recordingStepOf(node: *Instance) ?*history.Step {
    const document = if (common.isDocument(node)) node else (interfaces.Node.get_ownerDocument(node) catch return null) orelse return null;
    const stack = existingStackOf(document) orelse return null;
    return stack.recording;
}

/// A child list change: `node` went into (`.insert`) or came out of
/// (`.remove`) `parent`, before `reference`.
pub fn recordChild(allocator: std.mem.Allocator, step: *history.Step, comptime kind: enum { insert, remove }, parent: *Instance, node: *Instance, reference: ?*Instance) !void {
    var change: history.ChildChange = .{};
    change.parent.set(parent);
    change.node.set(node);
    change.reference.set(reference);
    errdefer {
        change.parent.release();
        change.node.release();
        change.reference.release();
    }
    try step.records.append(allocator, switch (kind) {
        .insert => .{ .insert_node = change },
        .remove => .{ .remove_node = change },
    });
}

/// Text `data` went into (`.insert`) or came out of (`.delete`) `node` at the
/// UTF-16 offset `offset`.
pub fn recordText(allocator: std.mem.Allocator, step: *history.Step, comptime kind: enum { insert, delete }, node: *Instance, offset: u32, data: []const u8) !void {
    if (data.len == 0) return;
    // A typing step keeps characters typed one after another into one Text
    // as one insertion: the step's last change inserted into this node and
    // ends where this one starts. Undoing the one insertion deletes what the
    // two did, redoing it inserts it again, so the step replays the same;
    // each typed character no longer holds a change of its own (~140 B, lane
    // edit3's retained-page measurement). Gecko merges the same way
    // (InsertTextTransaction::Merge into the open placeholder transaction);
    // Blink keeps an InsertIntoTextNodeCommand per character.
    if (kind == .insert and step.typing) {
        if (step.records.items.len > 0) {
            const last = &step.records.items[step.records.items.len - 1];
            if (last.* == .insert_text) {
                const previous = &last.insert_text;
                if (previous.node.hold.get() == node and previous.offset + common.utf16Length(previous.data) == offset) {
                    const old_len = previous.data.len;
                    previous.data = try allocator.realloc(previous.data, old_len + data.len);
                    @memcpy(previous.data[old_len..], data);
                    return;
                }
            }
        }
    }
    var change: history.TextChange = .{ .offset = offset };
    change.data = try allocator.dupe(u8, data);
    errdefer allocator.free(change.data);
    change.node.set(node);
    errdefer change.node.release();
    try step.records.append(allocator, switch (kind) {
        .insert => .{ .insert_text = change },
        .delete => .{ .delete_text = change },
    });
}

/// `element`'s attribute `name` changed from `old` to `new` (null: absent).
pub fn recordAttribute(allocator: std.mem.Allocator, step: *history.Step, element: *Instance, name: []const u8, old: ?[]const u8, new: ?[]const u8) !void {
    if (old == null and new == null) return;
    if (old != null and new != null and std.mem.eql(u8, old.?, new.?)) return;
    var change: history.AttributeChange = .{};
    change.name = try allocator.dupe(u8, name);
    errdefer allocator.free(change.name);
    change.old = if (old) |o| try allocator.dupe(u8, o) else null;
    errdefer if (change.old) |o| allocator.free(o);
    change.new = if (new) |n| try allocator.dupe(u8, n) else null;
    errdefer if (change.new) |n| allocator.free(n);
    change.element.set(element);
    errdefer change.element.release();
    try step.records.append(allocator, .{ .attribute = change });
}

/// `element`'s attribute `name` now, owned by `allocator`, or null.
pub fn attributeValue(allocator: std.mem.Allocator, element: *Instance, name: []const u8) !?[]u8 {
    var value = (try interfaces.Element.call_getAttribute(element, DOMString.initInterned(name))) orelse return null;
    defer value.deinit(element.ctx.allocator);
    return try allocator.dupe(u8, value.asSlice());
}

/// Around a write to `element`'s attribute `name` that has no Edit (the
/// attribute and style writers): `begin` reads its value before, `end`
/// records the change into the recording step, if any.
pub const AttributeWrite = struct {
    step: ?*history.Step = null,
    allocator: std.mem.Allocator,
    element: *Instance,
    name: []const u8,
    old: ?[]u8 = null,

    pub fn begin(element: *Instance, name: []const u8) !AttributeWrite {
        const allocator = element.ctx.allocator;
        var write: AttributeWrite = .{ .allocator = allocator, .element = element, .name = name };
        write.step = recordingStepOf(element);
        if (write.step != null) write.old = try attributeValue(allocator, element, name);
        return write;
    }

    pub fn end(self: *AttributeWrite) !void {
        defer if (self.old) |old| self.allocator.free(old);
        const step = self.step orelse return;
        const new = try attributeValue(self.allocator, self.element, self.name);
        defer if (new) |n| self.allocator.free(n);
        try recordAttribute(self.allocator, step, self.element, self.name, self.old, new);
    }

    /// The write failed: nothing to record.
    pub fn abandon(self: *AttributeWrite) void {
        if (self.old) |old| self.allocator.free(old);
        self.old = null;
    }
};

/// A selection as a step keeps it.
fn snapshotSelection(selection: *Instance, out: *history.Selection) void {
    out.release();
    const anchor = (interfaces.Selection.get_anchorNode(selection) catch null) orelse return;
    const focus = (interfaces.Selection.get_focusNode(selection) catch null) orelse return;
    out.anchor.node.set(anchor);
    out.anchor.offset = interfaces.Selection.get_anchorOffset(selection) catch 0;
    out.focus.node.set(focus);
    out.focus.offset = interfaces.Selection.get_focusOffset(selection) catch 0;
    out.present = true;
}

/// Whether `selection` is where `recorded` says.
fn selectionIs(selection: *Instance, recorded: *const history.Selection) bool {
    const anchor = interfaces.Selection.get_anchorNode(selection) catch return false;
    if (!recorded.present) return anchor == null;
    if (anchor == null or anchor.? != recorded.anchor.node.hold.get()) return false;
    const focus = (interfaces.Selection.get_focusNode(selection) catch return false) orelse return false;
    if (focus != recorded.focus.node.hold.get()) return false;
    return (interfaces.Selection.get_anchorOffset(selection) catch return false) == recorded.anchor.offset and
        (interfaces.Selection.get_focusOffset(selection) catch return false) == recorded.focus.offset;
}

/// The commands Blink runs as TypingCommands, whose steps merge.
pub fn isTyping(name: []const u8) bool {
    for ([_][]const u8{ "insertText", "delete", "forwardDelete", "insertLineBreak", "insertParagraph" }) |typing| {
        if (std.mem.eql(u8, name, typing)) return true;
    }
    return false;
}

/// One command's recording: the step its primitives append to.
pub const Recording = struct {
    stack: *history.UndoStack,
    step: *history.Step,
    /// The step is the open typing step this command merges into.
    merged: bool,
};

/// Start recording the command `edit` runs (`typing`: a typing command),
/// whose affected editing host is `host`. Null when nothing can record
/// (out of memory: the command still runs, unrecorded).
pub fn begin(edit: *Edit, typing: bool, host: *Instance) ?Recording {
    const stack = stackOf(edit.document, edit.allocator) catch return null;
    // A command inside another's recording (insertText's insertParagraph)
    // records into the same step.
    if (stack.recording != null) return null;
    if (typing) {
        if (stack.openTypingStep()) |open| {
            if (selectionIs(edit.selection, &open.ending_selection)) {
                stack.recording = open;
                edit.step = open;
                return .{ .stack = stack, .step = open, .merged = true };
            }
        }
    }
    stack.closeTyping();
    const step = stack.createStep() catch return null;
    step.typing = typing;
    snapshotSelection(edit.selection, &step.starting_selection);
    step.starting_root.set(host);
    stack.recording = step;
    edit.step = step;
    return .{ .stack = stack, .step = step, .merged = false };
}

/// The command ended: a step that changed something goes on the undo list
/// (Blink Editor::AppliedEditing -> UndoStack::RegisterUndoStep), one that
/// changed nothing is dropped. `host` is the affected editing host now.
pub fn end(edit: *Edit, recording: Recording, host: ?*Instance) void {
    recording.stack.recording = null;
    edit.step = null;
    const step = recording.step;
    if (recording.merged) {
        snapshotSelection(edit.selection, &step.ending_selection);
        return;
    }
    if (step.records.items.len == 0) {
        recording.stack.destroyStep(step);
        return;
    }
    snapshotSelection(edit.selection, &step.ending_selection);
    step.ending_root.set(host orelse step.starting_root.hold.get());
    recording.stack.registerUndoStep(step) catch {
        recording.stack.destroyStep(step);
        return;
    };
}

// ============================================================================
// The text of a field
// ============================================================================

/// What an edit of a field is to the step before it.
pub const FieldEdit = enum {
    /// Characters typed: one run with the typing and the deletions before them.
    types,
    /// Characters deleted: one run with the deletions before them, and the beginning
    /// of another after what was typed (Blink's TypingCommand::DeleteKeyPressed, which
    /// goes on with an open command of its own kind).
    deletes,
    /// A paste, a cut, a drop, a number that was stepped: a step of its own.
    apart,
};

/// `change` was made to the text of its field by the user: `document`'s history has it. What it
/// says of the strings is the caller's.
pub fn recordField(document: *Instance, by: FieldEdit, change: history.FieldChange) void {
    const allocator = document.ctx.allocator;
    const stack = stackOf(document, allocator) catch return;
    if (stack.recording != null) return;
    if (by != .apart) if (stack.openTypingStep()) |open| if (open.fieldChange()) |run| {
        if (goOn(allocator, run, by, &change) catch false) return;
    };
    stack.closeTyping();
    const step = stack.createStep() catch return;
    step.typing = by != .apart;
    takeField(allocator, step, by, change) catch return stack.destroyStep(step);
    stack.registerUndoStep(step) catch stack.destroyStep(step);
}

fn takeField(allocator: std.mem.Allocator, step: *history.Step, by: FieldEdit, change: history.FieldChange) !void {
    var own = change;
    own.deletes = by == .deletes;
    own.removed = try allocator.dupe(u8, change.removed);
    errdefer allocator.free(own.removed);
    own.inserted = try allocator.dupe(u8, change.inserted);
    errdefer allocator.free(own.inserted);
    try step.records.append(allocator, .{ .field = own });
}

/// `next`, which follows on the run of typing `run`, is made part of it; false when it does not.
fn goOn(allocator: std.mem.Allocator, run: *history.FieldChange, by: FieldEdit, next: *const history.FieldChange) !bool {
    if (run.field.instance != next.field.instance or run.field.generation != next.field.generation) return false;
    if (run.after.text != next.before.text or !std.meta.eql(run.after.selection, next.before.selection)) return false;
    if (by == .types) {
        if (next.removed.len != 0 or next.start != run.start + form_associated.utf16Length(run.inserted)) return false;
        const inserted = try std.mem.concat(allocator, u8, &.{ run.inserted, next.inserted });
        allocator.free(run.inserted);
        run.inserted = inserted;
        run.deletes = false;
    } else {
        if (!run.deletes or next.inserted.len != 0) return false;
        const backward = next.start + form_associated.utf16Length(next.removed) == run.start;
        if (!backward and next.start != run.start) return false;
        const removed = try std.mem.concat(allocator, u8, if (backward) &.{ next.removed, run.removed } else &.{ run.removed, next.removed });
        allocator.free(run.removed);
        run.removed = removed;
        run.start = next.start;
    }
    run.after = next.after;
    return true;
}

/// The focus has left `element`: what is typed into it when it is back is another run.
pub fn focusLeft(document: *Instance, element: *Instance) void {
    const stack = existingStackOf(document) orelse return;
    const open = stack.openTypingStep() orelse return;
    const change = open.fieldChange() orelse return;
    if (change.field.instance == element) stack.closeTyping();
}

const Direction = enum { back, again };

/// What becomes of a field's step whose turn it is.
const Turn = enum {
    holds,
    /// Nobody may write to the field now.
    waits,
    /// The field has left the page, or has a text that the user did not leave.
    over,
};

fn turnOf(document: *Instance, change: *const history.FieldChange, direction: Direction) Turn {
    if (!change.field.isLive()) return .over;
    const field = change.field.instance;
    if (!isConnected(field) or documentOf(field) != document) return .over;
    var text = user_input.fieldText(field) orelse return .over;
    defer text.deinit(field.ctx.allocator);
    if (!(if (direction == .back) &change.after else &change.before).is(text.asSlice())) return .over;
    return if (user_input.isMutableTextControl(field)) .holds else .waits;
}

/// The step that is next in `direction`; those of fields that are over are let go of. Null
/// when there is none, or when it has to wait.
fn nextStep(document: *Instance, stack: *history.UndoStack, direction: Direction) ?*history.Step {
    if (stack.recording != null) return null;
    while (if (direction == .back) stack.nextUndo() else stack.nextRedo()) |step| {
        const change = step.fieldChange() orelse return step;
        switch (turnOf(document, change, direction)) {
            .holds => return step,
            .waits => return null,
            .over => stack.destroyStep((if (direction == .back) stack.popUndo() else stack.popRedo()).?),
        }
    }
    return null;
}

/// Where the next undo of `document`, or the next redo, says what it does: the field of its
/// step, or the editing host. Null when there is nothing to do, and when the host has left the
/// document.
pub fn nextTarget(document: *Instance, is_redo: bool) ?*Instance {
    const stack = existingStackOf(document) orelse return null;
    const step = nextStep(document, stack, if (is_redo) .again else .back) orelse return null;
    if (step.fieldChange()) |change| return change.field.instance;
    const root = (if (is_redo) &step.ending_root else &step.starting_root).hold.get() orelse return null;
    return if (isConnected(root)) root else null;
}

/// The text of the field of `change` as it was before the step, or as it left it, with the
/// selection of then.
fn applyField(change: *const history.FieldChange, direction: Direction) void {
    const field = change.field.instance;
    const allocator = field.ctx.allocator;
    var value = user_input.fieldText(field) orelse return;
    defer value.deinit(allocator);
    const text = value.asSlice();
    const from, const to, const side = switch (direction) {
        .back => .{ change.inserted, change.removed, &change.before },
        .again => .{ change.removed, change.inserted, &change.after },
    };
    const start = form_associated.byteOffsetOfUtf16(text, change.start);
    if (!std.mem.startsWith(u8, text[start..], from)) return;
    const joined = std.mem.concat(allocator, u8, &.{ text[0..start], to, text[start + from.len ..] }) catch return;
    defer allocator.free(joined);
    user_input.writeField(field, joined, side.selection);
}

// ============================================================================
// Replaying
// ============================================================================

/// Blink's IsEditable for a primitive's precondition: the node is editable
/// content or an editing host.
fn isEditable(node: *Instance) bool {
    return common.isEditableOrEditingHost(node) catch false;
}

fn isConnected(node: *Instance) bool {
    return interfaces.Node.get_isConnected(node) catch false;
}

fn documentOf(node: *Instance) ?*Instance {
    return interfaces.Node.get_ownerDocument(node) catch null;
}

/// The node a hold held, null when it held none; error when the node it
/// held is gone (freed under it - a teardown net).
fn heldOrNull(hold: *const dom.node_holds.RefHold) error{Gone}!?*Instance {
    if (hold.hold.node == null) return null;
    return hold.hold.get() orelse error.Gone;
}

fn removeFromParent(node: *Instance) void {
    const parent = (common.parent(node) catch return) orelse return;
    _ = interfaces.Node.call_removeChild(parent, node) catch {};
}

fn setAttributeTo(element: *Instance, name: []const u8, value: ?[]const u8) void {
    if (value) |v| {
        common.setAttribute(element, name, v) catch {};
    } else {
        common.removeAttribute(element, name) catch {};
    }
}

/// Undo one primitive (its DoUnapply).
fn unapplyRecord(record: *const history.Record) void {
    switch (record.*) {
        .insert_node => |*change| {
            // InsertNodeBeforeCommand::DoUnapply: the reference's parent must
            // be editable; AppendNodeCommand::DoUnapply: the parent must be.
            const node = (heldOrNull(&change.node) catch return) orelse return;
            const reference = heldOrNull(&change.reference) catch return;
            const parent = if (reference) |r| (common.parent(r) catch return) orelse return else (heldOrNull(&change.parent) catch return) orelse return;
            if (!isEditable(parent)) return;
            removeFromParent(node);
        },
        .remove_node => |*change| {
            // RemoveNodeCommand::DoUnapply: back into its parent before its
            // old next sibling, if the parent is editable; a reference that is
            // no longer the parent's child fails the insertion (ignored).
            const parent = (heldOrNull(&change.parent) catch return) orelse return;
            if (!isEditable(parent)) return;
            const node = (heldOrNull(&change.node) catch return) orelse return;
            const reference = heldOrNull(&change.reference) catch return;
            _ = interfaces.Node.call_insertBefore(parent, node, reference) catch {};
        },
        .insert_text => |*change| {
            // InsertIntoTextNodeCommand::DoUnapply.
            const node = (heldOrNull(&change.node) catch return) orelse return;
            if (!isEditable(node)) return;
            interfaces.CharacterData.call_deleteData(node, change.offset, common.utf16Length(change.data)) catch {};
        },
        .delete_text => |*change| {
            // DeleteFromTextNodeCommand::DoUnapply.
            const node = (heldOrNull(&change.node) catch return) orelse return;
            if (!isEditable(node)) return;
            interfaces.CharacterData.call_insertData(node, change.offset, DOMString.initInterned(change.data)) catch {};
        },
        .attribute => |*change| {
            // SetNodeAttributeCommand::DoUnapply (no editability check).
            const element = (heldOrNull(&change.element) catch return) orelse return;
            setAttributeTo(element, change.name, change.old);
        },
        .field => |*change| applyField(change, .back),
    }
}

/// Redo one primitive (its DoReapply, which is its DoApply).
fn reapplyRecord(record: *const history.Record) void {
    switch (record.*) {
        .insert_node => |*change| {
            const node = (heldOrNull(&change.node) catch return) orelse return;
            const reference = heldOrNull(&change.reference) catch return;
            if (reference) |r| {
                // InsertNodeBeforeCommand::DoApply: into the reference's
                // parent, if it has one and it is editable.
                const parent = (common.parent(r) catch return) orelse return;
                if (!isEditable(parent)) return;
                _ = interfaces.Node.call_insertBefore(parent, node, r) catch {};
                return;
            }
            // AppendNodeCommand::DoApply: not into a parent in the document
            // that is not editable.
            const parent = (heldOrNull(&change.parent) catch return) orelse return;
            if (!isEditable(parent) and isConnected(parent)) return;
            _ = interfaces.Node.call_appendChild(parent, node) catch {};
        },
        .remove_node => |*change| {
            // RemoveNodeCommand::DoApply: from its parent now, unless that is
            // a parent in the document that is not editable.
            const node = (heldOrNull(&change.node) catch return) orelse return;
            const parent = (common.parent(node) catch return) orelse return;
            if (!isEditable(parent) and isConnected(parent)) return;
            _ = interfaces.Node.call_removeChild(parent, node) catch {};
        },
        .insert_text => |*change| {
            const node = (heldOrNull(&change.node) catch return) orelse return;
            if (!isEditable(node)) return;
            interfaces.CharacterData.call_insertData(node, change.offset, DOMString.initInterned(change.data)) catch {};
        },
        .delete_text => |*change| {
            const node = (heldOrNull(&change.node) catch return) orelse return;
            if (!isEditable(node)) return;
            interfaces.CharacterData.call_deleteData(node, change.offset, common.utf16Length(change.data)) catch {};
        },
        .attribute => |*change| {
            const element = (heldOrNull(&change.element) catch return) orelse return;
            setAttributeTo(element, change.name, change.new);
        },
        .field => |*change| applyField(change, .again),
    }
}

/// Blink UndoStep's CorrectedSelectionAfterCommand + ChangeSelectionAfterCommand:
/// the recorded selection where its nodes are still in the document (and
/// the offsets still fit), else no selection.
fn restoreSelection(document: *Instance, recorded: *const history.Selection) void {
    const selection = (interfaces.Document.call_getSelection(document) catch return) orelse return;
    if (recorded.present) {
        const anchor = recorded.anchor.node.hold.get();
        const focus = recorded.focus.node.hold.get();
        if (anchor != null and focus != null and isConnected(anchor.?) and isConnected(focus.?) and
            (common.nodeLength(anchor.?) catch 0) >= recorded.anchor.offset and (common.nodeLength(focus.?) catch 0) >= recorded.focus.offset)
        {
            interfaces.Selection.call_setBaseAndExtent(selection, anchor.?, recorded.anchor.offset, focus.?, recorded.focus.offset) catch {};
            return;
        }
    }
    interfaces.Selection.call_removeAllRanges(selection) catch {};
}

/// The editing hosts a replayed step announces itself at.
const Roots = struct {
    starting: dom.node_holds.RefHold = .{},
    ending: dom.node_holds.RefHold = .{},

    fn of(step: *const history.Step) Roots {
        var roots: Roots = .{};
        roots.starting.set(step.starting_root.hold.get());
        roots.ending.set(step.ending_root.hold.get());
        return roots;
    }

    fn release(self: *Roots) void {
        self.starting.release();
        self.ending.release();
    }
};

/// Whether `document` has a step to undo (the undo command's enabled).
pub fn canUndo(document: *Instance) bool {
    return nextStep(document, existingStackOf(document) orelse return false, .back) != null;
}

/// Whether `document` has a step to redo (the redo command's enabled).
pub fn canRedo(document: *Instance) bool {
    return nextStep(document, existingStackOf(document) orelse return false, .again) != null;
}

pub const Fire = *const fn (target: *Instance, input_type: []const u8) void;

/// The undo command's action (Blink UndoStack::Undo -> UndoStep::Unapply):
/// the last step's primitives undone in reverse, the starting selection
/// restored, the step moved to the redo list, then input (inputType
/// historyUndo) at the editing hosts it edited. Whether there was a step.
/// `by_key`: the focus goes along to a field, as it does in Chrome for the
/// user's keys and not for a script's command.
pub fn undo(document: *Instance, by_key: bool, fire: Fire) bool {
    const stack = existingStackOf(document) orelse return false;
    const step = nextStep(document, stack, .back) orelse return false;
    _ = stack.popUndo();
    if (step.fieldChange()) |change| {
        const field = change.field;
        applyField(change, .back);
        stack.registerRedoStep(step) catch stack.destroyStep(step);
        fire(field.instance, "historyUndo");
        if (by_key) focusField(field);
        return true;
    }
    var index = step.records.items.len;
    while (index > 0) {
        index -= 1;
        unapplyRecord(&step.records.items[index]);
    }
    restoreSelection(document, &step.starting_selection);
    var roots = Roots.of(step);
    defer roots.release();
    stack.registerRedoStep(step) catch stack.destroyStep(step);
    announce(&roots, "historyUndo", fire);
    return true;
}

/// The redo command's action (Blink UndoStack::Redo -> UndoStep::Reapply):
/// the last undone step's primitives redone in order, the ending selection
/// restored, the step back on the undo list (the redo list kept), then input
/// (inputType historyRedo). Whether there was a step.
pub fn redo(document: *Instance, by_key: bool, fire: Fire) bool {
    const stack = existingStackOf(document) orelse return false;
    const step = nextStep(document, stack, .again) orelse return false;
    _ = stack.popRedo();
    if (step.fieldChange()) |change| {
        const field = change.field;
        applyField(change, .again);
        stack.in_redo = true;
        stack.registerUndoStep(step) catch stack.destroyStep(step);
        stack.in_redo = false;
        fire(field.instance, "historyRedo");
        if (by_key) focusField(field);
        return true;
    }
    for (step.records.items) |*record| reapplyRecord(record);
    restoreSelection(document, &step.ending_selection);
    var roots = Roots.of(step);
    defer roots.release();
    stack.in_redo = true;
    stack.registerUndoStep(step) catch stack.destroyStep(step);
    stack.in_redo = false;
    announce(&roots, "historyRedo", fire);
    return true;
}

fn focusField(link: history.FieldChange.Link) void {
    if (!link.isLive() or !isConnected(link.instance)) return;
    const document = documentOf(link.instance) orelse return;
    const focusing = @import("../focus.zig");
    if (focusing.designatedAreaOf(document) != link.instance) focusing.focusForUserGesture(link.instance);
}

/// Blink DispatchInputEventEditableContentChanged(starting root, ending
/// root, ...): input at the starting root, and at the ending root when it
/// is another.
fn announce(roots: *const Roots, input_type: []const u8, fire: Fire) void {
    const starting = roots.starting.hold.get();
    const ending = roots.ending.hold.get();
    if (starting) |root| fire(root, input_type);
    if (ending) |root| if (root != starting) fire(root, input_type);
}
