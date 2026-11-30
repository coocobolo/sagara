//! Tests for the native-free selection module: anchors and bounded extraction.

const std = @import("std");
const testing = std.testing;

const Selection = @import("Selection.zig");
const term = @import("term/term.zig");
const test_option = @import("term/test_fixtures.zig").test_option;

test "Selection: resolveAnchor detects scrolling and eviction" {
    const normal = Selection.resolveAnchor(.{ .row = 5, .captured_scroll_gen = 100 }, 100, 50);
    try testing.expectEqual(@as(?i64, 5), normal);

    const scrolled = Selection.resolveAnchor(.{ .row = 5, .captured_scroll_gen = 100 }, 110, 50);
    try testing.expectEqual(@as(?i64, -5), scrolled);

    const evicted = Selection.resolveAnchor(.{ .row = 0, .captured_scroll_gen = 0 }, 100, 50);
    try testing.expectEqual(@as(?i64, null), evicted);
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
