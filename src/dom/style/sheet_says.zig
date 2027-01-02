//! What the rules of a sheet, or a style attribute, say that their document has to know (css.declarations.Says): that something names a resource, moves, has a size
//! remembered, sets the sides of a scroll snap or has a scroll container snap. A document does nothing for these before the first that says so, and so every rule that comes, or is written to, is
//! asked. All of it is asked in one look: a rule was gone over once for each question, and every new question was one more for every change of every sheet (GitHub #1834).
//!
//! `SheetRecord.says` keeps what no rule of a sheet says, and what one does.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const css = @import("css");
const resource_loading = @import("resource_loading.zig");
const Rule = @import("rules.zig").Rule;
const SheetRecord = @import("sheet.zig").SheetRecord;

const Entry = css.declarations.Entry;
const DeclarationBlock = css.declarations.DeclarationBlock;
pub const Says = css.declarations.Says;

/// What of `open` a declaration of `block` says.
pub fn ofBlock(block: *const DeclarationBlock, open: Says) Says {
    var left = open;
    for (block.entries.items) |*entry| {
        if (builtin.mode == .debug and !ofEntry(entry, .all).without(entry.maySay()).isNone()) invariant.fail(@src(), "a declaration says what its longhand and the kind of its value are said not to");
        const may = entry.maySay().of(left);
        if (may.isNone()) continue;
        left = left.without(ofEntry(entry, may));
        if (left.isNone()) break;
    }
    return open.without(left);
}

fn ofEntry(entry: *const Entry, may: Says) Says {
    return .{
        .loads = may.loads and resource_loading.entryNamesResource(entry),
        .animates = may.animates and entry.animates(),
        .remembers = may.remembers and entry.remembers(),
        .scroll_sides = may.scroll_sides and entry.setsScrollSide(),
        .snaps = may.snaps and entry.snaps(),
    };
}

/// `ofBlock` of `rule`'s, whose declarations are in the sheet's text still: it names no resource, and whether it may have a size remembered or a box snap was seen when its
/// end was looked for (css.block_text.laterEnd).
fn ofUnread(rule: *Rule, block: *const DeclarationBlock, open: Says) callconv(hot) Says {
    const left = open.without(.{ .loads = true, .remembers = !block.kind.animated, .snaps = !block.kind.animated });
    return if (left.isNone()) .{} else css.block_text.says(rule.unreadText(), left);
}

/// What of `open` `rule` says, a rule in it, or one of the sheet that it imports.
pub fn ofRule(rule: *Rule, open: Says) callconv(hot) Says {
    // (There is no rule in one that is unread: css.block_text.laterEnd.)
    if (rule.data == .style and rule.data.style.block.kind.unread) return ofUnread(rule, &rule.data.style.block, open);
    return ofWhole(rule, open);
}

fn ofWhole(rule: *Rule, open: Says) Says {
    var found: Says = .{ .loads = open.loads and resource_loading.ruleNamesResource(rule) };
    if (rule.blockPlace()) |block| found = found.with(ofBlock(block, open.without(found)));
    if (rule.data == .import) if (rule.data.import.child) |child| {
        found = found.with(ofSheet(child, open.without(found)));
    };
    if (rule.children()) |children| for (children.items) |child| {
        const left = open.without(found);
        if (left.isNone()) break;
        found = found.with(ofRule(child, left));
    };
    return found;
}

/// What of `open` a rule of `record` says, or of a sheet that it imports, every rule asked: of a sheet that has not read its rules yet, what its text may say.
pub fn ofSheet(record: *SheetRecord, open: Says) Says {
    return ofRules(record, open, true);
}

/// The same without the sheets that it imports.
pub fn ofOwn(record: *SheetRecord, open: Says) Says {
    return ofRules(record, open, false);
}

fn ofRules(record: *SheetRecord, open: Says, comptime has_imports: bool) Says {
    var found: Says = .{};
    if (record.text) |text| {
        found.loads = open.loads and resource_loading.sheetTextNamesResource(text);
        if (record.rules == null) return found.with(css.block_text.says(text, open));
    }
    if (record.rules) |rules| for (rules.items) |rule| {
        const left = open.without(found);
        if (left.isNone()) break;
        if (has_imports or rule.data != .import) found = found.with(ofRule(rule, left));
    };
    return found;
}
