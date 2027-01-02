//! Which of a sheet's rules an element has, in one read of its style: for the tests on random pages that hold what the rules set against
//! `matches()`. Each asked for a property of every rule, 30 to 60 for an element, and that was two thirds of what they cost.
//!
//! Rule number k sets `--r<k>: <k>`. A rule for every element puts them all into `--all`, where those that no rule set are nothing.

/// - `tellRules(count, view)`: once for each document, before any of its styles are read; none of the properties is inherited.
/// - `allRules(count)`: the rule for every element and its `::before`, for the end of the sheet.
/// - `rulesOf(style)`: the numbers of the rules, as a set.
pub const script =
    \\globalThis.tellRules = (count, view = window) => { for (const name of ['all', ...Array.from({ length: count }, (_, k) => 'r' + k)]) view.CSS.registerProperty({ name: '--' + name, syntax: '*', inherits: false }); };
    \\globalThis.allRules = (count) => '\n*, *::before { --all: ' + Array.from({ length: count }, (_, k) => `var(--r${k},)`).join(' ') + ' }';
    \\globalThis.rulesOf = (style) => new Set((style.getPropertyValue('--all').match(/\d+/g) ?? []).map(Number));
;
