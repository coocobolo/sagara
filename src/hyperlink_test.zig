const std = @import("std");
const testing = std.testing;

const hyperlink = @import("hyperlink.zig");
const Hyperlink = @import("config/hyperlink.zig").Hyperlink;
const Terminal = @import("term/term.zig").Terminal(@import("term/test_fixtures.zig").test_option);

test "hyperlink: the menu follows the enabled switch" {
    var option: Hyperlink = .{};
    try testing.expect(hyperlink.menuEnabled(option));
    option.enabled = false;
    try testing.expect(!hyperlink.menuEnabled(option));
}

test "hyperlink: Ctrl+click resolves a link in the alternate screen" {
    const gpa = testing.allocator;
    var t: Terminal = try .init(gpa);
    defer t.deinit(gpa);
    var frame: Terminal.FrameType = try .init(gpa);
    defer frame.deinit(gpa);

    t.feed("\x1b[?1049h");
    t.feed("\x1b]8;;https://example.com\x1b\\link\x1b]8;;\x1b\\");
    try testing.expect(t.snapshot(&frame));
    try testing.expect(frame.is_alternate);

    const id = hyperlink.clickLinkId(&frame, 0, 0, true);
    try testing.expect(id != 0);
    try testing.expectEqualStrings("https://example.com", frame.hyperlink(id).?);
    try testing.expectEqual(@as(u16, 0), hyperlink.clickLinkId(&frame, 0, 0, false));
}
