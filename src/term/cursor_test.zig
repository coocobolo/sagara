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

test "Cursor.Style: every style has its documented shape, blink and DECSCUSR number" {
    // The numeric values are implementation (the shader reads the shape and
    // parity); DECSCUSR Ps is the enum value plus one (term.setCursorStyle).
    const Case = struct { style: Cursor.Style, shape: Cursor.Style.Shape, blink: Cursor.Style.Blink, ps: u16 };
    const cases = [_]Case{
        .{ .style = .blinking_block, .shape = .block, .blink = .on, .ps = 1 },
        .{ .style = .steady_block, .shape = .block, .blink = .off, .ps = 2 },
        .{ .style = .blinking_underline, .shape = .underline, .blink = .on, .ps = 3 },
        .{ .style = .steady_underline, .shape = .underline, .blink = .off, .ps = 4 },
        .{ .style = .blinking_beam, .shape = .beam, .blink = .on, .ps = 5 },
        .{ .style = .steady_beam, .shape = .beam, .blink = .off, .ps = 6 },
    };
    // The table covers every enum value exactly once.
    try testing.expectEqual(@as(usize, cases.len), std.enums.values(Cursor.Style).len);
    var seen = [_]bool{false} ** std.enums.values(Cursor.Style).len;
    for (cases) |c| {
        const i = @intFromEnum(c.style);
        try testing.expect(!seen[i]);
        seen[i] = true;
        try testing.expectEqual(c.shape, c.style.shape());
        try testing.expectEqual(c.blink, c.style.blink());
        try testing.expectEqual(c.ps, @as(u16, @intFromEnum(c.style)) + 1);
        // Even values blink, odd values are steady.
        try testing.expectEqual(c.blink == .on, (@intFromEnum(c.style) & 1) == 0);
    }
}
