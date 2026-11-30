//! Selection fuzz target: anchors, kinds and bounded text extraction over a
//! real terminal. Native-free, like every target.
//!
//! Invariants:
//!   - no panic, safety check or leak;
//!   - `resolveAnchor` never returns an anchor above eviction;
//!   - `extractText` never writes past its buffer.

const std = @import("std");
const testing = std.testing;

const harness = @import("harness.zig");
const Source = harness.Source;
const Selection = @import("../Selection.zig");
const term = @import("../term/term.zig");
const test_option = @import("../term/test_fixtures.zig").test_option;

const Terminal = term.Terminal(test_option);

fn run(src: *Source) !void {
    const gpa = testing.allocator;
    var t: Terminal = try .init(gpa);
    defer t.deinit(gpa);

    var bytes: [512]u8 = undefined;
    t.feed(src.chunk("pty", &bytes));
    t.end();

    const screen = t.active();
    const total: i64 = screen.total_lines_scrolled;
    const used: i64 = screen.scrollbackUsedAs(i64);
    // SEL-END-02 tracks out-of-grid columns and inverted endpoints; this
    // target stays in domain so it tests anchors and bounded extraction only.
    const rows_hi: i32 = @as(i32, @intCast(screen.active_rows)) -| 1;
    const cols_hi: u16 = @as(u16, @intCast(screen.active_cols)) -| 1;
    const row_a = src.range("row_a", i32, 0, rows_hi);
    const row_b = src.range("row_b", i32, 0, rows_hi);
    const col_a = src.range("col_a", u16, 0, cols_hi);
    const col_b = src.range("col_b", u16, 0, cols_hi);
    const lo_row = @min(row_a, row_b);
    const hi_row = @max(row_a, row_b);
    const lo_col = if (row_a == row_b) @min(col_a, col_b) else col_a;
    const hi_col = if (row_a == row_b) @max(col_a, col_b) else col_b;

    var selection: Selection = .empty;
    selection.kind = src.pick("kind", Selection.Kind);
    selection.phase = .selected;
    selection.range.start.set(lo_row, lo_col, total);
    selection.range.end.set(hi_row, hi_col, total);
    try testing.expect(selection.hasSelection());

    if (Selection.resolveAnchor(selection.range.start, total, used)) |anchor| {
        try testing.expect(anchor >= -used);
    }

    var buf: [128]u8 = undefined;
    const full = Selection.extractText(screen, selection, &buf);
    try testing.expect(full <= buf.len);
    const bounded = Selection.extractText(screen, selection, buf[0..8]);
    try testing.expect(bounded <= 8);
}

const seeds = [_][]const u8{
    "HELLOWORLD",
    "ABCDEFGHIJ\nKLMN",
    "\x1b[2Jabc",
};
const regressions = [_][]const u8{};

test "fuzz selection" {
    try harness.fuzz(run, &seeds, &regressions);
}

test "fuzz selection: seeded mutations" {
    try harness.seeded(run, &seeds, 0x5E1EC710);
}
