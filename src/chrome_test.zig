//! Unit and layout tests for the neutral window-chrome types.

const std = @import("std");
const testing = std.testing;

const chrome = @import("chrome.zig");

test "chrome: layout stays compact and deterministic" {
    try testing.expectEqual(@as(usize, 1), @sizeOf(chrome.Decoration.Preference));
    try testing.expectEqual(@as(usize, 1), @sizeOf(chrome.Decoration.Mode));
    try testing.expectEqual(@as(usize, 1), @sizeOf(chrome.ResizeEdge));
    try testing.expectEqual(@as(usize, 1), @sizeOf(chrome.State));
    try testing.expectEqual(@as(usize, 1), @sizeOf(chrome.Capabilities));
    try testing.expectEqual(@as(usize, 12), @sizeOf(chrome.Insets));
}

test "chrome: Decoration resolves with and without server support" {
    try testing.expectEqual(chrome.Decoration.Mode.server, chrome.Decoration.resolveWithServer(.auto));
    try testing.expectEqual(chrome.Decoration.Mode.server, chrome.Decoration.resolveWithServer(.server));
    try testing.expectEqual(chrome.Decoration.Mode.client, chrome.Decoration.resolveWithServer(.client));
    try testing.expectEqual(chrome.Decoration.Mode.none, chrome.Decoration.resolveWithServer(.none));

    try testing.expectEqual(chrome.Decoration.Mode.client, chrome.Decoration.resolveWithoutServer(.auto));
    try testing.expectEqual(chrome.Decoration.Mode.none, chrome.Decoration.resolveWithoutServer(.server));
    try testing.expectEqual(chrome.Decoration.Mode.client, chrome.Decoration.resolveWithoutServer(.client));
    try testing.expectEqual(chrome.Decoration.Mode.none, chrome.Decoration.resolveWithoutServer(.none));
}

test "chrome: State tracks tiling and floating resize eligibility" {
    const floating: chrome.State = .{ .activated = true };
    try testing.expect(!floating.isTiled());
    try testing.expect(floating.isResizableChrome());

    const maximized: chrome.State = .{ .activated = true, .maximized = true };
    try testing.expect(!maximized.isResizableChrome());

    const tiled: chrome.State = .{ .tiled_left = true };
    try testing.expect(tiled.isTiled());
    try testing.expect(!tiled.isResizableChrome());

    const full: chrome.State = .{ .fullscreen = true };
    try testing.expect(!full.isResizableChrome());
}

test "chrome: Insets reports native control presence" {
    try testing.expect(!chrome.Insets.zero.hasNativeControls());
    const macos: chrome.Insets = .{ .top = 28, .left = 78, .right = 0 };
    try testing.expect(macos.hasNativeControls());
    try testing.expect(!macos.eql(.zero));
}
