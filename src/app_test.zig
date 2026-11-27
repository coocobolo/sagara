//! App-level size/alignment invariants and host-event guards. These tests
//! are pure and need no window or GL context.

const std = @import("std");

const App = @import("App.zig");
const Window = @import("platform/Window.zig");
const Blur = @import("renderer/root.zig").Blur;

test "App: core struct size invariants" {
    const testing = std.testing;
    try testing.expectEqual(@as(usize, 56), @sizeOf(Blur.SceneKey));
    try testing.expectEqual(@as(usize, 8), @sizeOf(Window));
}

test "production Frame: URL snapshot size and alignment" {
    const testing = std.testing;
    try testing.expectEqual(@as(usize, 36520), @sizeOf(App.FrameType));
    try testing.expectEqual(@as(usize, 8), @alignOf(App.FrameType));
}

test "App: isValidContentScale rejects zero, negative, and non-finite scales" {
    const testing = std.testing;
    try testing.expect(App.isValidContentScale(1.0));
    try testing.expect(App.isValidContentScale(2.0));
    try testing.expect(!App.isValidContentScale(0.0));
    try testing.expect(!App.isValidContentScale(-1.5));
    try testing.expect(!App.isValidContentScale(std.math.nan(f32)));
    try testing.expect(!App.isValidContentScale(std.math.inf(f32)));
}
