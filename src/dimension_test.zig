const std = @import("std");
const testing = std.testing;

const dimension = @import("dimension.zig");

test "dimension: framebufferDimension accepts u16 range and rejects overflow" {
    const ok = dimension.framebufferDimension(1920, 1080) orelse return error.UnexpectedNull;
    try testing.expectEqual(@as(u16, 1920), ok.width);
    try testing.expectEqual(@as(u16, 1080), ok.height);

    const max_u16: u32 = std.math.maxInt(u16);
    const edge = dimension.framebufferDimension(max_u16, max_u16) orelse return error.UnexpectedNull;
    try testing.expectEqual(@as(u16, std.math.maxInt(u16)), edge.width);
    try testing.expectEqual(@as(u16, std.math.maxInt(u16)), edge.height);

    try testing.expectEqual(@as(?dimension.Dimension(u16), null), dimension.framebufferDimension(max_u16 + 1, 1080));
    try testing.expectEqual(@as(?dimension.Dimension(u16), null), dimension.framebufferDimension(1920, max_u16 + 1));
    try testing.expectEqual(@as(?dimension.Dimension(u16), null), dimension.framebufferDimension(std.math.maxInt(u32), std.math.maxInt(u32)));
}
