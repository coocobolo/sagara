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
    // Columns and endpoint order are unconstrained: extraction must clamp
    // out-of-grid columns and normalize inverted ranges before any lookup.
    const rows_hi: i32 = @as(i32, @intCast(screen.active_rows)) -| 1;
    const row_a = src.range("row_a", i32, 0, rows_hi);
    const row_b = src.range("row_b", i32, 0, rows_hi);
    const col_a = src.range("col_a", u16, 0, std.math.maxInt(u16));
    const col_b = src.range("col_b", u16, 0, std.math.maxInt(u16));

    var selection: Selection = .empty;
    selection.kind = src.pick("kind", Selection.Kind);
    selection.phase = .selected;
    selection.range.start.set(row_a, col_a, total);
    selection.range.end.set(row_b, col_b, total);
    try testing.expect(selection.hasSelection());

    if (Selection.resolveAnchor(selection.range.start, total, used)) |anchor| {
        try testing.expect(anchor >= -used);
    }

    var buf: [128]u8 = undefined;
    const full = Selection.extractText(screen, selection, &buf);
    try testing.expect(full <= buf.len);
    var bounded_buf: [8]u8 = undefined;
    const bounded = Selection.extractText(screen, selection, &bounded_buf);
    try testing.expect(bounded <= bounded_buf.len);

    // Out-of-grid columns must extract exactly like their clamped edge
    // column. Without this, a wrong-but-safe clamp passes the panic check.
    var clamped = selection;
    clamped.range.start.col = Selection.clampColumn(col_a, screen.active_cols);
    clamped.range.end.col = Selection.clampColumn(col_b, screen.active_cols);
    var clamped_buf: [128]u8 = undefined;
    const clamped_n = Selection.extractText(screen, clamped, &clamped_buf);
    try testing.expectEqual(clamped_n, full);
    try testing.expectEqualSlices(u8, clamped_buf[0..clamped_n], buf[0..full]);

    try testing.expectEqual(@as(usize, 0), Selection.extractText(screen, selection, buf[0..0]));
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
