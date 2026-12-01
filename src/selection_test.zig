//! Tests for the native-free selection module: anchors and bounded extraction.

const std = @import("std");
const testing = std.testing;

const Selection = @import("Selection.zig");
const term = @import("term/term.zig");
const screen = @import("term/screen.zig");
const test_option = @import("term/test_fixtures.zig").test_option;

const Screen = screen.Screen(test_option);

test "Selection: resolveAnchor detects scrolling and eviction" {
    const normal = Selection.resolveAnchor(.{ .row = 5, .captured_scroll_gen = 100 }, 100, 50);
    try testing.expectEqual(@as(?i64, 5), normal);

    const scrolled = Selection.resolveAnchor(.{ .row = 5, .captured_scroll_gen = 100 }, 110, 50);
    try testing.expectEqual(@as(?i64, -5), scrolled);

    const evicted = Selection.resolveAnchor(.{ .row = 0, .captured_scroll_gen = 0 }, 100, 50);
    try testing.expectEqual(@as(?i64, null), evicted);
}

test "Selection: out-of-grid columns clamp before any cell lookup" {
    var t = try term.Terminal(test_option).init(testing.allocator);
    defer t.deinit(testing.allocator);
    t.feed("HELLOWORLD");

    const selection: Selection = .{ .kind = .character, .phase = .selected, .range = .{
        .start = .{ .row = 0, .col = 0, .captured_scroll_gen = 0 },
        .end = .{ .row = 0, .col = 100, .captured_scroll_gen = 0 },
    } };
    var buf: [64]u8 = undefined;
    const n = Selection.extractText(t.active(), selection, &buf);
    // active_cols is 24; the end must clamp to column 23, not index a cell
    // outside the grid (which panicked before the fix).
    try testing.expectEqualStrings("HELLOWORLD", buf[0..n]);

    const inverted: Selection = .{ .kind = .character, .phase = .selected, .range = .{
        .start = .{ .row = 0, .col = 100, .captured_scroll_gen = 0 },
        .end = .{ .row = 0, .col = 3, .captured_scroll_gen = 0 },
    } };
    const inverted_n = Selection.extractText(t.active(), inverted, &buf);
    try testing.expectEqualStrings("LOWORLD", buf[0..inverted_n]);
}

test "Selection: clamping follows the live active grid, not max_cols" {
    var t = try term.Terminal(test_option).init(testing.allocator);
    defer t.deinit(testing.allocator);
    t.resize(2, 8);
    t.feed("ABCDEFGH");

    const selection: Selection = .{ .kind = .character, .phase = .selected, .range = .{
        .start = .{ .row = 0, .col = 0, .captured_scroll_gen = 0 },
        .end = .{ .row = 0, .col = 23, .captured_scroll_gen = 0 },
    } };
    var buf: [64]u8 = undefined;
    const n = Selection.extractText(t.active(), selection, &buf);
    try testing.expectEqualStrings("ABCDEFGH", buf[0..n]);
    try testing.expectEqual(@as(u16, 7), Selection.clampColumn(23, t.active().active_cols));
}

test "Selection: empty buffers and empty grids extract nothing" {
    var t = try term.Terminal(test_option).init(testing.allocator);
    defer t.deinit(testing.allocator);
    t.feed("HELLOWORLD");
    const selection: Selection = .{ .kind = .character, .phase = .selected, .range = .{
        .start = .{ .row = 0, .col = 0, .captured_scroll_gen = 0 },
        .end = .{ .row = 0, .col = 3, .captured_scroll_gen = 0 },
    } };
    var buf: [64]u8 = undefined;
    try testing.expectEqual(@as(usize, 0), Selection.extractText(t.active(), selection, buf[0..0]));

    // Terminal.resize clamps to 1x1, so drive Screen directly for the empty case.
    var empty = try Screen.init(testing.allocator, .alternate);
    defer empty.deinit(testing.allocator);
    empty.setActive(0, 0);
    try testing.expectEqual(@as(usize, 0), Selection.extractText(&empty, selection, &buf));
}

test "Selection: extractText is bounded by its buffer" {
    var t = try term.Terminal(test_option).init(testing.allocator);
    defer t.deinit(testing.allocator);
    t.feed("HELLOWORLD");

    const range: Selection.Range = .{
        .start = .{ .row = 0, .col = 0, .captured_scroll_gen = 0 },
        .end = .{ .row = 0, .col = 3, .captured_scroll_gen = 0 },
    };
    const selection: Selection = .{ .kind = .character, .phase = .selected, .range = range };

    var buf: [64]u8 = undefined;
    const n = Selection.extractText(t.active(), selection, &buf);
    try testing.expectEqualStrings("HELL", buf[0..n]);

    const bounded = Selection.extractText(t.active(), selection, buf[0..2]);
    try testing.expect(bounded <= 2);
}
