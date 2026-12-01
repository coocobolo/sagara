const std = @import("std");
const testing = std.testing;

const Cursor = @import("Cursor.zig");

test "Cursor: position and style shape" {
    const c: Cursor = .{ .row = 5, .col = 12 };
    const pos = c.position();
    try testing.expectEqual(5, pos[0]);
    try testing.expectEqual(12, pos[1]);

    try testing.expectEqual(Cursor.Style.Shape.block, Cursor.Style.blinking_block.shape());
    try testing.expectEqual(Cursor.Style.Blink.on, Cursor.Style.blinking_block.blink());
    try testing.expectEqual(Cursor.Style.Shape.underline, Cursor.Style.blinking_underline.shape());
    try testing.expectEqual(Cursor.Style.Shape.beam, Cursor.Style.steady_beam.shape());
    try testing.expectEqual(Cursor.Style.Blink.off, Cursor.Style.steady_beam.blink());

    const saved: Cursor.Saved = .{};
    try testing.expectEqual(0, saved.row);
    try testing.expectEqual(0, saved.col);
}
