const std = @import("std");
const testing = std.testing;

const cell = @import("cell.zig");
const Cell = cell.Cell;
const Style = cell.Style;
const UnderlineStyle = cell.UnderlineStyle;
const AttrFlags = cell.AttrFlags;
const Attr = cell.Attr;
const Kind = cell.Kind;

test "Cell: empty defaults" {
    const c = Cell.empty;
    try testing.expectEqual(0, c.codepoint);
    try testing.expectEqual(Kind.empty, c.kind);
    try testing.expectEqual(false, c.wrapped);
    try testing.expectEqual(Style.Table.default_id, c.style);
}

test "UnderlineStyle: SGR 4 sub-parameter values" {
    try testing.expectEqual(0, @intFromEnum(UnderlineStyle.none));
    try testing.expectEqual(1, @intFromEnum(UnderlineStyle.single));
    try testing.expectEqual(2, @intFromEnum(UnderlineStyle.double));
    try testing.expectEqual(3, @intFromEnum(UnderlineStyle.curly));
    try testing.expectEqual(4, @intFromEnum(UnderlineStyle.dotted));
    try testing.expectEqual(5, @intFromEnum(UnderlineStyle.dashed));
}

test "AttrFlags: default values" {
    const f: AttrFlags = .{};
    try testing.expect(!f.bold);
    try testing.expect(!f.dim);
    try testing.expect(!f.italic);
    try testing.expect(!f.blink);
    try testing.expect(!f.blink_rapid);
    try testing.expect(!f.reverse);
    try testing.expect(!f.invisible);
    try testing.expect(!f.strikethrough);
    try testing.expect(!f.overline);
    try testing.expectEqual(UnderlineStyle.none, f.underline);
}

test "Attr: defaults" {
    const a: Attr = .{};
    try testing.expect(a.colors.isDefault());
    try testing.expectEqual(Style.Table.default_id, a.id);
    try testing.expectEqual(Style.Table.default_id, a.blank_id);
}

test "Kind: column spans and predicates" {
    try testing.expectEqual(1, Kind.empty.columnSpan());
    try testing.expectEqual(1, Kind.narrow.columnSpan());
    try testing.expectEqual(2, Kind.wide_left.columnSpan());
    try testing.expectEqual(0, Kind.wide_right.columnSpan());
    try testing.expectEqual(1, Kind.grapheme.columnSpan());
    try testing.expectEqual(2, Kind.grapheme_wide.columnSpan());

    try testing.expect(!Kind.empty.isGrapheme());
    try testing.expect(Kind.grapheme.isGrapheme());
    try testing.expect(Kind.grapheme_wide.isGrapheme());

    try testing.expect(Kind.wide_left.isWideLeft());
    try testing.expect(Kind.grapheme_wide.isWideLeft());
    try testing.expect(!Kind.narrow.isWideLeft());
}

test "Cell: rightHalf preserves style and flags" {
    const left: Cell = .{
        .codepoint = '界',
        .kind = .wide_left,
        .flags = .{ .bold = true, .italic = true },
        .style = 42,
        .wrapped = true,
    };
    const right = left.rightHalf();
    try testing.expectEqual(Kind.wide_right, right.kind);
    try testing.expectEqual(@as(u32, 0), right.codepoint);
    try testing.expectEqual(@as(Style.Id, 42), right.style);
    try testing.expectEqual(left.flags, right.flags);
    try testing.expect(!right.wrapped);
}
