const std = @import("std");
const testing = std.testing;

const Dimension = @import("dimension.zig").Dimension;
const Framebuffer = @import("dimension.zig").Framebuffer;

test "dimension: Framebuffer fromPixels accepts u16 range and rejects overflow" {
    const ok = Framebuffer.fromPixels(1920, 1080) orelse return error.UnexpectedNull;
    try testing.expectEqual(@as(u16, 1920), ok.width);
    try testing.expectEqual(@as(u16, 1080), ok.height);

    const max_u16: u32 = std.math.maxInt(u16);
    const edge = Framebuffer.fromPixels(max_u16, max_u16) orelse return error.UnexpectedNull;
    try testing.expectEqual(@as(u16, std.math.maxInt(u16)), edge.width);
    try testing.expectEqual(@as(u16, std.math.maxInt(u16)), edge.height);

    try testing.expectEqual(@as(?Framebuffer, null), Framebuffer.fromPixels(max_u16 + 1, 1080));
    try testing.expectEqual(@as(?Framebuffer, null), Framebuffer.fromPixels(1920, max_u16 + 1));
    try testing.expectEqual(@as(?Framebuffer, null), Framebuffer.fromPixels(std.math.maxInt(u32), std.math.maxInt(u32)));
}

test "dimension: fromPixels uses the instantiated integer type" {
    const beyond_u16: u32 = std.math.maxInt(u16) + 1;
    const dim = Dimension(u32).fromPixels(beyond_u16, 7) orelse return error.UnexpectedNull;
    try testing.expectEqual(beyond_u16, dim.width);
    try testing.expectEqual(@as(u32, 7), dim.height);
}

test "dimension: toF32 converts both axes" {
    const dim = Framebuffer.fromPixels(1920, 1080) orelse return error.UnexpectedNull;
    const f = dim.toF32();
    try testing.expectEqual(@as(f32, 1920), f.width);
    try testing.expectEqual(@as(f32, 1080), f.height);
}

test "dimension: hasArea requires both axes non-zero" {
    try testing.expect(!Framebuffer.empty.hasArea());
    try testing.expect(!Framebuffer.fromPixels(10, 0).?.hasArea());
    try testing.expect(!Framebuffer.fromPixels(0, 10).?.hasArea());
    try testing.expect(Framebuffer.fromPixels(10, 20).?.hasArea());
}

test "dimension: eql compares both axes" {
    const a = Framebuffer.fromPixels(10, 20) orelse return error.UnexpectedNull;
    const same = Framebuffer.fromPixels(10, 20) orelse return error.UnexpectedNull;
    const other = Framebuffer.fromPixels(10, 21) orelse return error.UnexpectedNull;
    try testing.expect(a.eql(same));
    try testing.expect(!a.eql(other));
}
