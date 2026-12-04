const std = @import("std");

const Rgb = @import("Rgb.zig");
const fromU32 = Rgb.fromU32;
const parseSpec = Rgb.parseSpec;
const toU32 = Rgb.toU32;
const white = Rgb.white;

test "Rgb: conversions and packing" {
    const c = Rgb{ .r = 0x12, .g = 0x34, .b = 0x56 };
    try std.testing.expectEqual([3]u8{ 0x12, 0x34, 0x56 }, c.toArray());
    try std.testing.expectEqual(c, Rgb.fromU32(c.toU32()));

    const rgba = c.toRgba(128);
    try std.testing.expectEqual([4]f32{ 0x12, 0x34, 0x56, 128 }, rgba);

    const norm = (Rgb{ .r = 255, .g = 0, .b = 128 }).toNormalizedRgba(1.0);
    try std.testing.expectApproxEqAbs(1.0, norm[0], 0.001);
    try std.testing.expectApproxEqAbs(0.0, norm[1], 0.001);
    try std.testing.expectApproxEqAbs(128.0 / 255.0, norm[2], 0.001);
    try std.testing.expectApproxEqAbs(1.0, norm[3], 0.001);
}

test "Rgb: toU32/fromU32 round-trip and the low alpha byte" {
    // Every channel value, one at a time.
    for (0..256) |v| {
        const c: u8 = @intCast(v);
        for ([_]Rgb{
            .{ .r = c, .g = 0, .b = 0 },
            .{ .r = 0, .g = c, .b = 0 },
            .{ .r = 0, .g = 0, .b = c },
        }) |rgb| {
            const key = rgb.toU32();
            try std.testing.expectEqual(@as(u8, 0xFF), @as(u8, @truncate(key)));
            try std.testing.expectEqual(rgb, Rgb.fromU32(key));
        }
    }
    // A spread over all three channels at once.
    var r: usize = 0;
    while (r < 256) : (r += 17) {
        var g: usize = 0;
        while (g < 256) : (g += 17) {
            var b: usize = 0;
            while (b < 256) : (b += 17) {
                const rgb = Rgb{ .r = @intCast(r), .g = @intCast(g), .b = @intCast(b) };
                try std.testing.expectEqual(rgb, Rgb.fromU32(rgb.toU32()));
            }
        }
    }
}

test "Rgb: parseSpec scales rgb: channels of every width" {
    // 1 digit is multiplied by 17, 2 used as-is, 3 shifted right 4,
    // 4 shifted right 8.
    try std.testing.expectEqual(Rgb{ .r = 0xFF, .g = 0x88, .b = 0x00 }, parseSpec("rgb:f/8/0").?);
    try std.testing.expectEqual(Rgb{ .r = 0xFF, .g = 0x80, .b = 0x00 }, parseSpec("rgb:ff/80/00").?);
    try std.testing.expectEqual(Rgb{ .r = 0xFF, .g = 0x80, .b = 0x00 }, parseSpec("rgb:fff/800/000").?);
    try std.testing.expectEqual(Rgb{ .r = 0xFF, .g = 0x80, .b = 0x00 }, parseSpec("rgb:ffff/8000/0000").?);
    // Hex is case-insensitive in every form.
    try std.testing.expectEqual(Rgb{ .r = 0xFF, .g = 0x88, .b = 0x00 }, parseSpec("#F80").?);
    try std.testing.expectEqual(Rgb{ .r = 0xFF, .g = 0x80, .b = 0x00 }, parseSpec("#Ff8000").?);
    try std.testing.expectEqual(Rgb{ .r = 0xFF, .g = 0x80, .b = 0x00 }, parseSpec("#FFFF80000000").?);
    // Malformed channels or widths return null.
    try std.testing.expectEqual(@as(?Rgb, null), parseSpec("rgb:g/0/0"));
    try std.testing.expectEqual(@as(?Rgb, null), parseSpec("rgb:12345/0/0"));
    try std.testing.expectEqual(@as(?Rgb, null), parseSpec("rgb:/0/0"));
    try std.testing.expectEqual(@as(?Rgb, null), parseSpec("#xyz"));
    try std.testing.expectEqual(@as(?Rgb, null), parseSpec("#1234567"));
}

test "Rgb: lerp clamps the parameter to the endpoints" {
    const a = Rgb{ .r = 10, .g = 20, .b = 30 };
    const b = Rgb{ .r = 200, .g = 210, .b = 220 };
    try std.testing.expectEqual(a, Rgb.lerp(a, b, -1.0));
    try std.testing.expectEqual(b, Rgb.lerp(a, b, 2.0));
    try std.testing.expectEqual(a, Rgb.lerp(a, b, 0.0));
    try std.testing.expectEqual(b, Rgb.lerp(a, b, 1.0));
}

test "Rgb: parseSpec" {
    try std.testing.expectEqual(Rgb{ .r = 0xFF, .g = 0x00, .b = 0xFF }, Rgb.parseSpec("#f0f").?);
    try std.testing.expectEqual(Rgb{ .r = 0x12, .g = 0x34, .b = 0x56 }, Rgb.parseSpec("#123456").?);
    try std.testing.expectEqual(Rgb{ .r = 0x12, .g = 0x56, .b = 0x9a }, Rgb.parseSpec("#123456789abc").?);
    try std.testing.expectEqual(Rgb{ .r = 0x12, .g = 0x34, .b = 0x56 }, Rgb.parseSpec("rgb:12/34/56").?);
    try std.testing.expectEqual(Rgb{ .r = 0xFF, .g = 0xFF, .b = 0xFF }, Rgb.parseSpec("white").?);
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseSpec(""));
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseSpec("#12345"));
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseSpec("rgb:12/34"));
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseSpec("rgb:12/34/56/78"));
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseSpec("invalid_color_xyz"));
}

test "Rgb: lerp interpolation" {
    const c1 = Rgb{ .r = 0, .g = 100, .b = 200 };
    const c2 = Rgb{ .r = 100, .g = 200, .b = 0 };

    const mid = Rgb.lerp(c1, c2, 0.5);
    try std.testing.expectEqual(@as(u8, 50), mid.r);
    try std.testing.expectEqual(@as(u8, 150), mid.g);
    try std.testing.expectEqual(@as(u8, 100), mid.b);

    const start = Rgb.lerp(c1, c2, 0.0);
    try std.testing.expectEqual(c1, start);

    const end = Rgb.lerp(c1, c2, 1.0);
    try std.testing.expectEqual(c2, end);
}

test "Rgb: toNormalizedRgba matches exact f32 division for all 0..255 channel values" {
    for (0..256) |v| {
        const c: u8 = @intCast(v);
        const expected: f32 = @as(f32, @floatFromInt(c)) / 255.0;
        const rgba = (Rgb{ .r = c, .g = c, .b = c }).toNormalizedRgba(0.85);
        try std.testing.expectEqual(expected, rgba[0]);
        try std.testing.expectEqual(expected, rgba[1]);
        try std.testing.expectEqual(expected, rgba[2]);
        try std.testing.expectEqual(@as(f32, 0.85), rgba[3]);
    }
}
