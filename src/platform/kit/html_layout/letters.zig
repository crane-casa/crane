//! The letters of a line of text, one after the other, with the edges between
//! them: where a caret stands, and which letter a point is nearest to. What a
//! layout adds up word by word (inline.zig `Collector.text`) is gone over letter
//! by letter here, for who asks (control_text.zig, page_text.zig).

const std = @import("std");
const platform = @import("platform");
const text_metrics = @import("text_metrics.zig");

const LayoutStyle = platform.LayoutStyle;

/// From `at` to `end` in `text`.
pub const Letters = struct {
    font: text_metrics.Font,
    transform: LayoutStyle.TextTransform,
    collapses: bool,
    text: []const u8,
    at: usize,
    end: usize,
    /// Where the next one begins.
    x: f64,
    /// Where the line has no more room: the spaces that hang there have none
    /// (inline.zig `hang`).
    most: f64 = std.math.inf(f64),
    /// How wide the hyphen is that the line ends with, behind its last letter: a
    /// soft one, which is of the letter before it and has no width itself.
    hyphen: f64 = 0,
    /// What stands before the next one is a space, or the start of a line: of several
    /// spaces that collapse, the first one stands there.
    after_space: bool = true,

    pub fn of(style: *const LayoutStyle, text: []const u8, from: usize, to: usize, x: f64) Letters {
        return .{ .font = .of(style), .transform = style.text_transform, .collapses = collapsesSpaces(style), .text = text, .at = from, .end = to, .x = x };
    }

    pub const Letter = struct { from: usize, left: f64, right: f64 };

    pub fn next(self: *Letters) ?Letter {
        if (self.at >= self.end) return null;
        const from = self.at;
        const len = text_metrics.letterLength(self.text[from..self.end]);
        self.at += len;
        const before = self.x;
        self.x = @min(@max(self.most, before), before + self.widthOf(from, len));
        self.after_space = isSpace(self.text[from]);
        return .{ .from = from, .left = before, .right = self.x };
    }

    /// The width of the letter at `from`, with what its face has between it and the next one of the text (inline.zig `Collector.joins`).
    fn widthOf(self: *const Letters, from: usize, len: usize) f64 {
        const letter = self.text[from..][0..len];
        var after = from + len;
        if (isSpace(letter[0])) {
            if (self.collapses and self.after_space) return 0;
            if (letter[0] == '\t' and !self.collapses) return 8 * self.font.width(" ");
            if (self.collapses) while (after < self.text.len and isSpace(self.text[after])) : (after += 1) {};
            return self.font.width(" ") + self.font.between(' ', self.letterAt(after));
        }
        const own = self.letterAt(from);
        var changed: [1]u8 = undefined;
        const width = if (len == 1 and own < 0x80) one: {
            changed[0] = @intCast(own);
            break :one self.font.width(&changed);
        } else self.font.width(letter);
        return width + self.font.between(own, self.letterAt(after));
    }

    /// The letter that the layout has at `at` in the text; 0 where there is none, or a break.
    fn letterAt(self: *const Letters, at: usize) u21 {
        if (at >= self.text.len) return 0;
        const byte = self.text[at];
        if (isSpace(byte)) return if (self.collapses or byte == ' ') ' ' else 0;
        if (byte >= 0x80) return text_metrics.ends(self.text[at..][0..text_metrics.letterLength(self.text[at..])])[0];
        return switch (self.transform) {
            .uppercase => std.ascii.toUpper(byte),
            .lowercase => std.ascii.toLower(byte),
            .capitalize => if (at == 0 or isSpace(self.text[at - 1])) std.ascii.toUpper(byte) else byte,
            .none => byte,
        };
    }

    /// Where the edge before the letter at `offset` is; behind the last one for what is
    /// after it.
    pub fn edgeAt(self: Letters, offset: usize) f64 {
        var letters = self;
        while (letters.next()) |letter| if (letter.from >= offset) return letter.left;
        return if (offset >= self.end) letters.x + self.hyphen else letters.x;
    }

    /// The edge of a letter that is nearest to `x`: before which one, or the end,
    /// for what is over the hyphen there too.
    pub fn nearestTo(self: Letters, x: f64) usize {
        var letters = self;
        while (letters.next()) |letter| if (x < (letter.left + letter.right) / 2) return letter.from;
        return self.end;
    }
};

pub fn isSpace(byte: u8) bool {
    return switch (byte) {
        ' ', '\t', '\n', '\r', 0x0c => true,
        else => false,
    };
}

/// Whether several spaces are one in a text of `style` (CSS Text 3 4.1.1).
pub fn collapsesSpaces(style: *const LayoutStyle) bool {
    return style.white_space_collapse == .collapse or style.white_space_collapse == .preserve_breaks;
}
