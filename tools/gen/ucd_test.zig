//! Tests for the UCD line parser's malformed-input policy. A vendored data
//! file that carries a bad range must fail the build by default, and only
//! drop the line when the generator was told to skip.

const std = @import("std");
const testing = std.testing;

const ucd = @import("ucd.zig");

test "gen ucd: parseMalformed accepts exactly the two policies" {
    try testing.expectEqual(ucd.Malformed.reject, ucd.parseMalformed("--malformed=reject").?);
    try testing.expectEqual(ucd.Malformed.skip, ucd.parseMalformed("--malformed=skip").?);
    try testing.expect(ucd.parseMalformed("--malformed=warn") == null);
    try testing.expect(ucd.parseMalformed("--malformed") == null);
    try testing.expect(ucd.parseMalformed("reject") == null);
}

test "gen ucd: codePoint rejects values that do not fit u21 unless told to skip" {
    try testing.expectEqual(@as(?u21, 0x41), try ucd.codePoint(0x41, .reject));
    try testing.expectEqual(@as(?u21, 0x41), try ucd.codePoint(0x41, .skip));
    try testing.expectError(error.MalformedCodePoint, ucd.codePoint(0x20_0000, .reject));
    try testing.expectEqual(@as(?u21, null), try ucd.codePoint(0x20_0000, .skip));
}

test "gen ucd: parseLine reads single and range lines" {
    var fields: [ucd.max_fields][]const u8 = undefined;

    const one = (try ucd.parseLine("0041 ; Lu # A", .reject, &fields)).?;
    try testing.expectEqual(@as(u21, 0x41), one.first);
    try testing.expectEqual(@as(u21, 0x41), one.last);
    try testing.expectEqualStrings("Lu", one.value);

    const range = (try ucd.parseLine("0300..036F ; Mn", .reject, &fields)).?;
    try testing.expectEqual(@as(u21, 0x0300), range.first);
    try testing.expectEqual(@as(u21, 0x036F), range.last);
    try testing.expectEqualStrings("Mn", range.value);
}

test "gen ucd: parseLine ignores blank, comment-only and fieldless lines" {
    var fields: [ucd.max_fields][]const u8 = undefined;

    try testing.expect((try ucd.parseLine("", .reject, &fields)) == null);
    try testing.expect((try ucd.parseLine("   # comment", .reject, &fields)) == null);
    try testing.expect((try ucd.parseLine("0041 no semicolon", .reject, &fields)) == null);
}

test "gen ucd: parseLine applies the policy to a reversed range" {
    var fields: [ucd.max_fields][]const u8 = undefined;

    try testing.expectError(error.MalformedRange, ucd.parseLine("0042..0041 ; Lu", .reject, &fields));
    try testing.expect((try ucd.parseLine("0042..0041 ; Lu", .skip, &fields)) == null);
}

test "gen ucd: parseLine drops or rejects a code point that does not fit u21" {
    var fields: [ucd.max_fields][]const u8 = undefined;

    try testing.expectError(error.MalformedCodePoint, ucd.parseLine("200000 ; Lu", .reject, &fields));
    try testing.expect((try ucd.parseLine("200000 ; Lu", .skip, &fields)) == null);
}
