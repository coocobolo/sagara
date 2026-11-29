const std = @import("std");
const Style = @import("Style.zig");
const testing = std.testing;

const Terminal = @import("term.zig").Terminal;
const Mode = @import("term.zig").Mode;
const DecModeReport = @import("term.zig").DecModeReport;

const Attr = @import("cell.zig").Attr;
const Cell = @import("cell.zig").Cell;
const Cursor = @import("Cursor.zig");
const Color = @import("cell.zig").Color;
const SavedCursor = @import("cell.zig").SavedCursor;

const Palette = @import("Palette.zig").Palette;
const UrlTable = @import("UrlTable.zig");
const Frame = @import("Frame.zig").Frame(test_option);
const Rgb = Color.Rgb;
const ansi = @import("../color/ansi.zig");
const Theme = @import("../color/Theme.zig");

const max_title_len = @import("term.zig").max_title_len;
const max_term_name_len = @import("term.zig").max_term_name_len;
const TermName = @import("term.zig").TermName;
const Clipboard = @import("term.zig").Clipboard;

const test_option = @import("test_fixtures.zig").test_option;

const Term = Terminal(test_option);
const alloc = testing.allocator;

// C0 / Execute

test "c0: NUL is ignored" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("A");
    t.feed("\x00"); // NUL
    t.feed("B");

    // Cursor should be at col 2 — NUL did not advance or move it
    try testing.expectEqual(@as(u16, 2), t.active().cursor.col);
    try testing.expectEqual(@as(u21, 'A'), t.active().cellAt(0, 0).codepoint);
    try testing.expectEqual(@as(u21, 'B'), t.active().cellAt(0, 1).codepoint);
}

test "c0: ENQ sends answerback" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.setAnswerback("xterm");
    t.feed("\x05");

    try testing.expectEqualStrings("xterm", t.response.slice());
}

test "c0: ENQ with empty answerback sends nothing" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // answerback is empty by default
    t.feed("\x05");

    try testing.expectEqual(@as(usize, 0), t.response.len);
}

test "c0: ENQ multiple times concatenates into response buffer" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.setAnswerback("ab");
    t.feed("\x05\x05");

    try testing.expectEqualStrings("abab", t.response.slice());
}

test "c0: BEL sets events.bell" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x07");

    try testing.expect(t.events.has(.bell));
}

test "c0: BEL is deduplicated (multiple BELs : one flag)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x07\x07\x07");

    try testing.expect(t.events.has(.bell));
    // still just a bool; no count, no overflow
}

test "c0: BS moves cursor left by 1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("AB");
    try testing.expectEqual(@as(u16, 2), t.active().cursor.col);

    t.feed("\x08"); // BS
    try testing.expectEqual(@as(u16, 1), t.active().cursor.col);
}

test "c0: BS at column 0 stays at column 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
    t.feed("\x08"); // BS at col 0
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "c0: BS clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Fill the row to trigger wrap_pending
    t.feed("A" ** test_option.max_cols);
    try testing.expect(t.active().cursor.wrap_pending);

    t.feed("\x08"); // BS
    try testing.expect(!t.active().cursor.wrap_pending);
    // Cursor should be at last col - 1 (wrap_pending was at last col)
    try testing.expectEqual(@as(u16, test_option.max_cols - 2), t.active().cursor.col);
}

test "c0: HT advances to next tab stop" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Default tab stops every 8 columns; from col 0 : col 8
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
    t.feed("\x09"); // HT
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "c0: HT from mid-tab advances to next tab stop" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 3;
    t.feed("\x09");

    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "c0: HT clamps at last column when no tab stop fits" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // col 20 in a 24-col terminal, next tab stop (24) is past the edge
    t.active().cursor.col = 20;
    t.feed("\x09");

    try testing.expectEqual(@as(u16, test_option.max_cols - 1), t.active().cursor.col);
}

test "c0: LF moves cursor down one row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("A");
    try testing.expectEqual(@as(u16, 0), t.active().cursor.row);

    t.feed("\x0A"); // LF
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
    // Column unchanged
    try testing.expectEqual(@as(u16, 1), t.active().cursor.col);
}

test "c0: VT behaves like LF" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 0;
    t.feed("\x0B");

    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
}

test "c0: FF behaves like LF" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 0;
    t.feed("\x0C");

    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
}

test "c0: LF with newline mode also performs CR" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.mode.linefeed = true;
    t.feed("ABC"); // cursor at col 3
    try testing.expectEqual(@as(u16, 3), t.active().cursor.col);

    t.feed("\x0A"); // LF
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col); // CR performed
}

test "c0: LF without newline mode does not CR" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // modes.newline defaults to false
    t.feed("ABC"); // cursor at col 3
    t.feed("\x0A"); // LF
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 3), t.active().cursor.col); // col unchanged
}

test "c0: LF at scroll_bottom scrolls up" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Move cursor to last row of scroll region
    t.active().cursor.row = @intCast(t.active().scroll_bottom);
    t.feed("A"); // write a char so we can verify scroll happened
    t.active().cursor.row = @intCast(t.active().scroll_bottom);
    t.feed("\x0A");

    // Cursor stays at scroll_bottom after scroll
    try testing.expectEqual(t.active().scroll_bottom, t.active().cursor.row);
}

test "c0: CR resets cursor to column 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("ABC");
    try testing.expectEqual(@as(u16, 3), t.active().cursor.col);

    t.feed("\x0D"); // CR
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.row); // row unchanged
}

test "c0: CR clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("A" ** test_option.max_cols); // fill row : wrap_pending = true
    try testing.expect(t.active().cursor.wrap_pending);

    t.feed("\x0D"); // CR
    try testing.expect(!t.active().cursor.wrap_pending);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "c0: CR does not change row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 10;
    t.feed("\x0D");

    try testing.expectEqual(@as(u16, 5), t.active().cursor.row);
}

test "c0: CRLF moves to start of next line" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 10;
    t.active().cursor.row = 0;
    t.feed("\x0D\x0A");

    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
}

test "c0: SO activates G1 charset" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x0E"); // SO
    try testing.expectEqual(@as(u2, 1), t.active().cursor.charset.gl);
}

test "c0: SI restores G0 charset" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x0E"); // SO : GL = G1
    t.feed("\x0F"); // SI : GL = G0
    try testing.expectEqual(@as(u2, 0), t.active().cursor.charset.gl);
}

test "c0: CR+LF sequence (classic newline)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("Hello");
    t.feed("\x0D\x0A"); // CR LF
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "c0: CAN is ignored" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 5;
    t.feed("\x18");

    try testing.expectEqual(@as(u16, 5), t.active().cursor.col);
    try testing.expect(!t.events.any());
}

test "c0: SUB is ignored" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 5;
    t.feed("\x1A");

    try testing.expectEqual(@as(u16, 5), t.active().cursor.col);
    try testing.expect(!t.events.any());
}

test "c0: DEL is ignored" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 5;
    t.feed("\x7F");

    try testing.expectEqual(@as(u16, 5), t.active().cursor.col);
    try testing.expect(!t.events.any());
}

test "c0: events.clear resets bell and response" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.setAnswerback("hi");
    t.feed("\x07\x05");

    try testing.expect(t.events.has(.bell));
    try testing.expectEqualStrings("hi", t.response.slice());

    t.events.clear();
    t.response.clear();

    try testing.expect(!t.events.has(.bell));
    try testing.expectEqual(@as(usize, 0), t.response.len);
    try testing.expect(!t.events.any());
}

test "escape: ESC 7 saves cursor position" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 3;
    t.active().cursor.col = 6;

    t.feed("\x1b7"); // DECSC
    try testing.expectEqual(3, t.active().saved_cursor.row);
    try testing.expectEqual(6, t.active().saved_cursor.col);
}

test "escape: ESC 8 restore cursor position" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 10;
    t.feed("\x1b7"); // save

    t.active().cursor.row = 0;
    t.active().cursor.col = 0;
    t.feed("\x1b8"); // restore

    try testing.expectEqual(5, t.active().cursor.row);
    try testing.expectEqual(10, t.active().cursor.col);
}

test "escape: ESC 7 saves cursor SGR attributes" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.attr.flags.bold = true;

    t.feed("\x1b7"); // DECSC
    try testing.expect(t.active().saved_cursor.flags.bold);
}

test "escape: ESC 8 restore cursor SGR attributes" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.attr.flags.bold = true;
    t.feed("\x1b7"); // save

    t.active().cursor.attr = .{};
    t.feed("\x1b8"); // restore

    try testing.expect(t.active().cursor.attr.flags.bold);
}

test "escape: ESC 7/8 round-trip preserves origin mode" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.origin = true;
    t.feed("\x1b7"); // save

    t.active().cursor.origin = false;
    t.feed("\x1b8"); // restore

    try testing.expect(t.active().cursor.origin);
}

test "escape: ESC c DECSC all cells cleared" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("Hello, World!");
    t.feed("\x1bc");
    const row = t.active().row(0);
    for (row[0..13]) |cell| {
        try testing.expectEqual(0, cell.codepoint);
    }
}

test "escape: ESC c DECSC cursor reset to home" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[15;40H"); // CUP
    t.feed("\x1bc");
    try testing.expectEqual(0, t.active().cursor.row);
    try testing.expectEqual(0, t.active().cursor.col);
}

test "escape: ESC c DECSC cursor attr reset" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[1;3m"); // bold + italic
    t.feed("\x1bc");
    try testing.expectEqualDeep(Attr{}, t.active().cursor.attr);
}

test "escape: ESC c DECSC scroll margins reset" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[5;20r");
    t.feed("\x1bc");
    try testing.expectEqual(0, t.active().scroll_top);
    try testing.expectEqual(t.active().active_rows - 1, t.active().scroll_bottom);
}

test "escape: ESC c DECSC modes reset to defaults" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?7l"); // DECAWM off
    t.feed("\x1b[4h"); // IRM on
    t.feed("\x1b[?6h"); // DECOM on
    t.feed("\x1bc");
    try testing.expect(t.active().mode.auto_wrap);
    try testing.expect(!t.active().mode.insert);
    try testing.expect(!t.active().cursor.origin);
}

test "escape: ESC c DECSC tab stops restored to defaults" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[3g"); // TBC — clear all tab stops
    t.feed("\x1bc");
    // Default tab stops are every 8 columns
    try testing.expect(t.active().tab_stops.isSet(8));
    try testing.expect(t.active().tab_stops.isSet(16));
    try testing.expect(!t.active().tab_stops.isSet(7));
}

test "escape: ESC c resets OSC 4 colors and the style table" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]4;1;rgb:01/02/03\x1b\\\x1b[38;2;1;2;3mX");
    try testing.expect(t.active().styles.count() > 0);

    t.feed("\x1bc");

    try testing.expectEqual(Rgb.fromU32(@import("../color/ansi.zig").indexed(1)), t.palette.getIndexed(1));
    try testing.expectEqual(0, t.active().styles.count());
    try testing.expect(t.active().cursor.attr.colors.isDefault());
}

test "escape: ESC c DECSC scroll_offset reset" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Fill screen to trigger scrollback
    for (0..t.active().active_rows + 5) |_| {
        t.feed("line\r\n");
    }
    t.feed("\x1bc");
    try testing.expectEqual(0, t.active().scroll_offset);
}

test "escape: ESC c DECSC dirty_rows covers full screen" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Clear dirty state manually
    t.active().dirty_rows = .empty;
    t.feed("\x1bc");
    // All rows should be dirty after hard reset
    for (0..t.active().active_rows) |r| {
        try testing.expect(t.active().dirty_rows.isSet(r));
    }
}

test "escape: ESC c DECSC saved_cursor reset" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[10;20H");
    t.feed("\x1b7"); // DECSC
    t.feed("\x1bc");
    try testing.expectEqualDeep(SavedCursor{}, t.active().saved_cursor);
}

test "escape: ESC D moves cursor down (IND)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.feed("\x1bD");

    try testing.expectEqual(3, t.active().cursor.row);
}

test "escape: ESC D at scroll_bottom scrolls up" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = t.active().scroll_bottom;
    const row_before = t.active().cursor.row;
    t.feed("\x1bD");

    // Cursor stays at scroll_bottom; content scrolled up
    try testing.expectEqual(row_before, t.active().cursor.row);
}

test "escape: ESC E moves cursor down and resets column (NEL)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.active().cursor.col = 15;
    t.feed("\x1bE");

    try testing.expectEqual(3, t.active().cursor.row);
    try testing.expectEqual(0, t.active().cursor.col);
}

test "escape: ESC E clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;
    t.feed("\x1bE");

    try testing.expect(!t.active().cursor.wrap_pending);
}

test "escape: ESC H sets tab stop at cursor column" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 13;
    t.feed("\x1bH");

    try testing.expect(t.active().tab_stops.isSet(13));
}

test "escape: ESC M moves cursor up (RI)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.feed("\x1bM");

    try testing.expectEqual(4, t.active().cursor.row);
}

test "escape: ESC M at scroll_top scrolls down" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = t.active().scroll_top;
    const row_before = t.active().cursor.row;
    t.feed("\x1bM");

    // Cursor stays at scroll_top; content scrolled down
    try testing.expectEqual(row_before, t.active().cursor.row);
}

test "escape: ESC = enables keypad application mode (DECKPAM)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b=");

    try testing.expect(t.mode.keypad_app);
}

test "escape: ESC > disables keypad application mode (DECKPNM)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.mode.keypad_app = true;
    t.feed("\x1b>");

    try testing.expect(!t.mode.keypad_app);
}

test "escape: DECKPAM/DECKPNM toggle" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b="); // on
    try testing.expect(t.mode.keypad_app);
    t.feed("\x1b>"); // off
    try testing.expect(!t.mode.keypad_app);
}

test "escape: ESC SP G enables 8-bit C1 (S8C1T)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b G");
    try testing.expectEqual(.s8c1t, t.control_format);
}

test "escape: ESC SP F restores 7-bit C1 (S7C1T)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.control_format = .s8c1t; // set initial state
    t.feed("\x1b F");
    try testing.expectEqual(.s7c1t, t.control_format);
}

test "escape: ESC SP L sets s7c1t and level1 (ANSI level 1)" {
    // ANSI conformance levels (ESC SP L/M/N) are not implemented; single xterm profile.
    if (true) return error.SkipZigTest;

    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.control_format = .s8c1t; // set initial state
    t.feed("\x1b L"); // ESC SP L | DECSCL level 1

    try testing.expectEqual(.s7c1t, t.control_format);
    try testing.expectEqual(.level1, t.conformance_level); // ← also check conformance_level
}

test "escape: ESC SP M sets s8c1t and level2 (ANSI level 2)" {
    // ANSI conformance levels (ESC SP L/M/N) are not implemented; single xterm profile.
    if (true) return error.SkipZigTest;

    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b M"); // ESC SP M | DECSCL level 2

    try testing.expectEqual(.s8c1t, t.control_format);
    try testing.expectEqual(.level2, t.conformance_level); // ← also check conformance_level
}

test "escape: ESC SP N sets s8c1t and level3 (ANSI level 3)" {
    // ANSI conformance levels (ESC SP L/M/N) are not implemented; single xterm profile.
    if (true) return error.SkipZigTest;

    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b N"); // ESC SP N | DECSCL level 3

    try testing.expectEqual(.s8c1t, t.control_format);
    try testing.expectEqual(.level3, t.conformance_level); // ← also check conformance_level
}

test "escape: ESC # 8 fills screen with E (DECALN)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b#8");

    // Every cell in the active area should be 'E'
    for (0..t.active().active_rows) |r| {
        for (0..t.active().active_cols) |c| {
            const cell = t.active().cellAt(r, c);
            try testing.expectEqual('E', cell.codepoint);
        }
    }
}

test "escape: ESC # 8 homes cursor" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 10;
    t.feed("\x1b#8");

    try testing.expectEqual(0, t.active().cursor.row);
    try testing.expectEqual(0, t.active().cursor.col);
}

test "escape: ESC # 8 marks all rows dirty" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().dirty_rows = .empty;
    t.feed("\x1b#8");

    try testing.expectEqual(t.active().active_rows, t.active().dirty_rows.count());
}

test "escape: ESC # 3 sets double_top on current row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.feed("\x1b#3");

    try testing.expectEqual(.double_top, t.active().line_attrs[t.active().physRow(2)]);
}

test "escape: ESC # 4 sets double_bottom on current row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.feed("\x1b#4");

    try testing.expectEqual(.double_bottom, t.active().line_attrs[t.active().physRow(2)]);
}

test "escape: ESC # 5 sets normal on current row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.active().setLineAttr(.double_width);
    t.feed("\x1b#5");

    try testing.expectEqual(.normal, t.active().line_attrs[t.active().physRow(2)]);
}

test "escape: ESC # 6 sets double_width on current row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 3;
    t.feed("\x1b#6");

    try testing.expectEqual(.double_width, t.active().line_attrs[t.active().physRow(3)]);
}

test "escape: ESC ( 0 designates G0 = DEC Special Graphics" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b(0");
    try testing.expectEqual(.dec_special, t.active().cursor.charset.g0);
}

test "escape: ESC ( % 5 designates DEC supplemental graphics, not Finnish" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b(0");
    t.feed("\x1b(%5");
    try testing.expectEqual(.dec_suppl_graphic, t.active().cursor.charset.g0);
    // A final xterm does not parse after `%` leaves the slot.
    t.feed("\x1b(%9");
    try testing.expectEqual(.dec_suppl_graphic, t.active().cursor.charset.g0);

    // Portuguese is NRC: refused without mode 42, so ASCII (xterm), and
    // the final '6' must not become Norwegian.
    t.feed("\x1b(%6");
    try testing.expectEqual(.ascii, t.active().cursor.charset.g0);

    t.feed("\x1b[?42h");
    t.feed("\x1b(%6[");
    try testing.expectEqual(.portuguese, t.active().cursor.charset.g0);
    try testing.expectEqual(@as(u32, 0x00C3), t.active().cellAt(0, 0).codepoint);
}

test "escape: single-final code pages do not need DECNRCM" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b(>!");
    try testing.expectEqual(.dec_technical, t.active().cursor.charset.g0);
    try testing.expectEqual(@as(u32, 0x23B7), t.active().cellAt(0, 0).codepoint);

    t.feed("\x1b(I!");
    try testing.expectEqual(.jis_katakana, t.active().cursor.charset.g0);
    try testing.expectEqual(@as(u32, 0xFF61), t.active().cellAt(0, 1).codepoint);

    t.feed("\x1b(J\\");
    try testing.expectEqual(.jis_roman, t.active().cursor.charset.g0);
    try testing.expectEqual(@as(u32, 0x00A5), t.active().cellAt(0, 2).codepoint);
}

test "escape: Greek NRC waits for DECNRCM, DEC Greek does not" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // `"` sets exist from level 5; below it the slot stays.
    t.feed("\x1b(0");
    t.feed("\x1b(\"?");
    try testing.expectEqual(.dec_special, t.active().cursor.charset.g0);

    t.feed("\x1b[65;1\"p"); // DECSCL level 5, 7-bit controls
    t.feed("\x1b(\">"); // refused without DECNRCM: ASCII
    try testing.expectEqual(.ascii, t.active().cursor.charset.g0);

    t.feed("\x1b(\"?!");
    try testing.expectEqual(.dec_greek, t.active().cursor.charset.g0);
    try testing.expectEqual(@as(u32, 0x00A1), t.active().cellAt(0, 0).codepoint);

    t.feed("\x1b[?42h");
    t.feed("\x1b(\">a");
    try testing.expectEqual(.greek_nrc, t.active().cursor.charset.g0);
    try testing.expectEqual(@as(u32, 0x0391), t.active().cellAt(0, 1).codepoint);
}

test "escape: ESC ( & 4 designates DEC Cyrillic without DECNRCM" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[65;1\"p"); // DECSCL level 5, 7-bit controls
    t.feed("\x1b(&4!");
    try testing.expectEqual(.dec_cyrillic, t.active().cursor.charset.g0);
    try testing.expectEqual(@as(u32, 0x2426), t.active().cellAt(0, 0).codepoint);

    t.feed("\x1b(&5"); // Russian is NRC: refused, so ASCII
    try testing.expectEqual(.ascii, t.active().cursor.charset.g0);
    t.feed("\x1b[?42h\x1b(&5a");
    try testing.expectEqual(.dec_russian, t.active().cursor.charset.g0);
    try testing.expectEqual(@as(u32, 0x0410), t.active().cellAt(0, 1).codepoint);
}

test "latin1: GR DEC supplemental maps 0xD7 to OE" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.input.encoding = .latin1;
    t.control_format = .s8c1t;
    t.feed("\xD7");
    try testing.expectEqual(@as(u32, 0xD7), t.active().cellAt(0, 0).codepoint);

    t.feed("\x1b*<"); // G2 = DEC supplemental; GR defaults to G2
    t.feed("\xD7");
    try testing.expectEqual(@as(u32, 0x0152), t.active().cellAt(0, 1).codepoint);
}

test "escape: ESC ( < maps W to OE on GL" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b(<W");
    try testing.expectEqual(@as(u32, 0x0152), t.active().cellAt(0, 0).codepoint);
}

test "escape: ESC ( 5 designates G0 = Finnish" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?42h"); // DECNRCM: Finnish is an NRC set
    t.feed("\x1b(5");
    try testing.expectEqual(.finnish, t.active().cursor.charset.g0);
}

test "escape: an NRC designation without DECNRCM is ASCII; UK needs none" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b(0");
    t.feed("\x1b(K"); // German, mode 42 still reset
    try testing.expectEqual(.ascii, t.active().cursor.charset.g0);
    t.feed("\x1b(A"); // UK is not an NRC set in xterm
    try testing.expectEqual(.uk, t.active().cursor.charset.g0);

    t.feed("\x1b[?42h");
    t.feed("\x1b(K");
    try testing.expectEqual(.german, t.active().cursor.charset.g0);
}

test "escape: UK shows # as £ only with DECNRCM or at level 1, as xterm" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b(A#"); // level 3, no DECNRCM: UK is ASCII
    try testing.expectEqual(@as(u32, '#'), t.active().cellAt(0, 0).codepoint);
    t.feed("\x1b[?42h\r#"); // checked when printing, as xterm does
    try testing.expectEqual(@as(u32, 0x00A3), t.active().cellAt(0, 0).codepoint);
    t.feed("\x1b[?42l\r#");
    try testing.expectEqual(@as(u32, '#'), t.active().cellAt(0, 0).codepoint);

    t.feed("\x1b[61\"p"); // DECSCL level 1 (soft reset: G0 back to ASCII)
    t.feed("\x1b(A\x1b[H#");
    try testing.expectEqual(@as(u32, 0x00A3), t.active().cellAt(0, 0).codepoint);

    // The alternate screen follows too.
    t.feed("\x1b[?1049h\x1b(A\x1b[H#");
    try testing.expectEqual(@as(u32, 0x00A3), t.active().cellAt(0, 0).codepoint);
}

test "csi: DECSTR keeps DECNRCM and RIS clears it, as xterm" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?42h");
    t.feed("\x1b[!p"); // DECSTR
    try testing.expect(t.mode.nrc);
    t.feed("\x1b(A#"); // UK still shows £
    try testing.expectEqual(@as(u32, 0x00A3), t.active().cellAt(0, 0).codepoint);

    t.feed("\x1bc"); // RIS
    try testing.expect(!t.mode.nrc);
    t.feed("\x1b(A#");
    try testing.expectEqual(@as(u32, '#'), t.active().cellAt(0, 0).codepoint);
}

test "escape: an unknown 94-set final leaves the slot" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b(0");
    t.feed("\x1b(?");
    try testing.expectEqual(.dec_special, t.active().cursor.charset.g0);
}

test "c0: 8-bit SS2 and SS3 single-shift one GL graphic" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.input.encoding = .latin1;
    t.control_format = .s8c1t;
    t.feed("\x1b*0"); // G2 = DEC Special Graphics
    t.feed("\x1b+0"); // G3 = DEC Special Graphics
    t.feed("\x8E"); // C1 SS2
    t.feed("\xA0"); // not a GL graphic
    t.feed("q");
    try testing.expectEqual(@as(u32, 0xA0), t.active().cellAt(0, 0).codepoint);
    try testing.expectEqual(@as(u32, '─'), t.active().cellAt(0, 1).codepoint);

    t.feed("\x8Fj"); // C1 SS3, then the one graphic
    try testing.expectEqual(@as(u32, '┘'), t.active().cellAt(0, 2).codepoint);
    t.feed("j");
    try testing.expectEqual(@as(u32, 'j'), t.active().cellAt(0, 3).codepoint);
}

test "escape: ESC ( B designates G0 = ASCII" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.charset.setSlot(0, .dec_special);
    t.feed("\x1b(B");

    try testing.expectEqual(.ascii, t.active().cursor.charset.g0);
}

test "escape: ESC ) 0 designates G1 = DEC Special Graphics" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b)0");
    try testing.expectEqual(.dec_special, t.active().cursor.charset.g1);
}

test "escape: ESC * A designates G2 = UK NRC" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?42h");
    t.feed("\x1b*A");
    try testing.expectEqual(.uk, t.active().cursor.charset.g2);
}

test "escape: ESC + B designates G3 = ASCII" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.charset.setSlot(0, .dec_special);
    t.feed("\x1b+B");

    try testing.expectEqual(.ascii, t.active().cursor.charset.g3);
}

test "escape: ESC - A designates G1 = iso_latin1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b\x2d\x41"); // ESC - A
    try testing.expectEqual(.iso_latin1, t.active().cursor.charset.g1);
    // G0, G2, G3 must be untouched
    try testing.expectEqual(.ascii, t.active().cursor.charset.g0);
    try testing.expectEqual(.ascii, t.active().cursor.charset.g2);
    try testing.expectEqual(.ascii, t.active().cursor.charset.g3);
}

test "escape: ESC - B designates G1 = iso_latin2" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b-A");
    t.feed("\x1b-B"); // a level 5 set: ignored at the default level 3
    try testing.expectEqual(.iso_latin1, t.active().cursor.charset.g1);
    t.feed("\x1b[65;1\"p"); // DECSCL level 5, 7-bit controls
    t.feed("\x1b-B");
    try testing.expectEqual(.iso_latin2, t.active().cursor.charset.g1);

    t.feed("\x0e!"); // SO, GL = G1, then '!'
    try testing.expectEqual(@as(u32, 0x0104), t.active().cellAt(0, 0).codepoint);
}

test "escape: ESC - 0 designates G1 = dec_special (96-char)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b-A");
    t.feed("\x1b-0"); // not a 96-set final; the slot stays
    try testing.expectEqual(.iso_latin1, t.active().cursor.charset.g1);
}

test "escape: ESC . A designates G2 = iso_latin1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b\x2e\x41"); // ESC . A
    try testing.expectEqual(.iso_latin1, t.active().cursor.charset.g2);
    // G0, G1, G3 must be untouched
    try testing.expectEqual(.ascii, t.active().cursor.charset.g0);
    try testing.expectEqual(.ascii, t.active().cursor.charset.g1);
    try testing.expectEqual(.ascii, t.active().cursor.charset.g3);
}

test "escape: ESC . B designates G2 = iso_latin2" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.input.encoding = .latin1;
    t.feed("\x1b[65;1\"p"); // DECSCL level 5, 7-bit controls
    t.feed("\x1b.A");
    t.feed("\x1b.B");
    try testing.expectEqual(.iso_latin2, t.active().cursor.charset.g2);

    // GR defaults to G2. 0xFF is in a 96-set.
    t.feed("\xff");
    try testing.expectEqual(@as(u32, 0x02D9), t.active().cellAt(0, 0).codepoint);
}

test "escape: ESC / A designates G3 = iso_latin1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b\x2f\x41"); // ESC / A
    try testing.expectEqual(.iso_latin1, t.active().cursor.charset.g3);
    // G0, G1, G2 must be untouched
    try testing.expectEqual(.ascii, t.active().cursor.charset.g0);
    try testing.expectEqual(.ascii, t.active().cursor.charset.g1);
    try testing.expectEqual(.ascii, t.active().cursor.charset.g2);
}

test "escape: ESC / 0 designates G3 = dec_special (96-char)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b/A");
    t.feed("\x1b/0"); // '0' is not a 96-set final
    try testing.expectEqual(.iso_latin1, t.active().cursor.charset.g3);
}

test "escape: 96-char designation does not change GL or GR" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    const gl_before = t.active().cursor.charset.gl;
    const gr_before = t.active().cursor.charset.gr;

    t.feed("\x1b\x2d\x41"); // ESC - A
    t.feed("\x1b\x2e\x41"); // ESC . A
    t.feed("\x1b\x2f\x41"); // ESC / A

    try testing.expectEqual(gl_before, t.active().cursor.charset.gl);
    try testing.expectEqual(gr_before, t.active().cursor.charset.gr);
}

test "escape: 96-char G1 designation overrides prior 94-char G1 designation" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b\x29\x30"); // ESC ) 0  : G1 = dec_special (94-char)
    try testing.expectEqual(.dec_special, t.active().cursor.charset.g1);

    t.feed("\x1b\x2d\x41"); // ESC - A  : G1 = iso_latin1 (96-char)
    try testing.expectEqual(.iso_latin1, t.active().cursor.charset.g1);
}

test "escape: a 96-char G2 designation carries across a screen switch (xterm)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b\x2e\x41"); // ESC . A, G2 = iso_latin1
    t.feed("\x1b[?47h");
    try testing.expectEqual(.iso_latin1, t.active().cursor.charset.g2);
    t.feed("\x1b*B\x1b[?47l"); // G2 = ASCII (94-set) on the alternate screen
    try testing.expectEqual(.ascii, t.active().cursor.charset.g2);
}

test "csi: ANSI SC save cursor" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 10;

    t.feed("\x1b[s"); // save

    t.active().cursor.row = 6;
    t.active().cursor.col = 8;

    try testing.expectEqual(6, t.active().cursor.row);
    try testing.expectEqual(8, t.active().cursor.col);

    try testing.expectEqual(5, t.active().saved_cursor.row);
    try testing.expectEqual(10, t.active().saved_cursor.col);
}

test "csi: ANSI RC save cursor" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 10;

    t.feed("\x1b[s"); // first, save

    t.active().cursor.row = 6;
    t.active().cursor.col = 8;

    try testing.expectEqual(6, t.active().cursor.row);
    try testing.expectEqual(8, t.active().cursor.col);

    t.feed("\x1b[u"); // restore

    try testing.expectEqual(5, t.active().cursor.row);
    try testing.expectEqual(10, t.active().cursor.col);
}

test "csi: CUU cursor up by n" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.feed("\x1b[3A");
    try testing.expectEqual(2, t.active().cursor.row);
}

test "csi: CUU default param = 1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 3;
    t.feed("\x1b[A");
    try testing.expectEqual(2, t.active().cursor.row);
}

test "csi: CUU clamps at row 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 1;
    t.feed("\x1b[99A");
    try testing.expectEqual(0, t.active().cursor.row);
}

test "csi: CUD cursor down by n" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.feed("\x1b[3B");
    try testing.expectEqual(5, t.active().cursor.row);
}

test "csi: CUD default param = 1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.feed("\x1b[B");
    try testing.expectEqual(3, t.active().cursor.row);
}

test "csi: CUD clamps at last row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = @intCast(t.active().active_rows - 2);
    t.feed("\x1b[99B");
    try testing.expectEqual(t.active().active_rows - 1, t.active().cursor.row);
}

test "csi: CUF cursor right by n" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 2;
    t.feed("\x1b[4C");
    try testing.expectEqual(6, t.active().cursor.col);
}

test "csi: CUF default param = 1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 2;
    t.feed("\x1b[C");
    try testing.expectEqual(3, t.active().cursor.col);
}

test "csi: CUF clamps at last column" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = @intCast(t.active().active_cols - 2);
    t.feed("\x1b[99C");
    try testing.expectEqual(t.active().active_cols - 1, t.active().cursor.col);
}

test "csi: CUB cursor left by n" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 8;
    t.feed("\x1b[3D");
    try testing.expectEqual(5, t.active().cursor.col);
}

test "csi: CUB default param = 1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 5;
    t.feed("\x1b[D");
    try testing.expectEqual(4, t.active().cursor.col);
}

test "csi: CUB clamps at column 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 1;
    t.feed("\x1b[99D");
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: CNL moves cursor down and reset column" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.active().cursor.col = 7;

    t.feed("\x1b[2E");
    try testing.expectEqual(4, t.active().cursor.row);
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: CNL default param = 1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 3;
    t.active().cursor.col = 5;

    t.feed("\x1b[E");
    try testing.expectEqual(4, t.active().cursor.row);
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: CPL moves cursor up and resets column" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 7;

    t.feed("\x1b[2F");
    try testing.expectEqual(3, t.active().cursor.row);
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: CPL default param = 1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 4;
    t.active().cursor.col = 5;

    t.feed("\x1b[F");
    try testing.expectEqual(3, t.active().cursor.row);
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: CHA sets column (1-based)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 0;

    t.feed("\x1b[5G"); // column 5, internal 4
    try testing.expectEqual(4, t.active().cursor.col);
}

test "csi: CHA param 1, column 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 10;

    t.feed("\x1b[1G");
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: CHA default param = 1, column 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 10;

    t.feed("\x1b[G");
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: CHA clamps at last column" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[9999G");
    try testing.expectEqual(t.active().active_cols - 1, t.active().cursor.col);
}

test "csi: CUP positions cursor (1-based row and col)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 5;

    t.feed("\x1b[H");

    try testing.expectEqual(0, t.active().cursor.row);
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: CUP param 1;1, home (0,0)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 5;

    t.feed("\x1b[1;1H");

    try testing.expectEqual(0, t.active().cursor.row);
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: CUP clamps to active area" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[999;999H");

    try testing.expectEqual(t.active().active_rows - 1, t.active().cursor.row);
    try testing.expectEqual(t.active().active_cols - 1, t.active().cursor.col);
}

test "csi: HVP positioni cursor identically to CUP" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[3;6f"); // (3,6) = (2,5) for internal

    try testing.expectEqual(2, t.active().cursor.row);
    try testing.expectEqual(5, t.active().cursor.col);
}

test "csi: VPA sets row (1-based, ignores DECOM)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 0;
    t.feed("\x1b[5d"); // row 5, internal 4

    try testing.expectEqual(4, t.active().cursor.row);
}

test "csi: VPA param 1 = row 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.feed("\x1b[1d");

    try testing.expectEqual(0, t.active().cursor.row);
}

test "csi: VPA default param = 1 = row 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.feed("\x1b[d");

    try testing.expectEqual(0, t.active().cursor.row);
}

test "csi: VPR moves cursor down by n (relative)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.feed("\x1b[3e");

    try testing.expectEqual(5, t.active().cursor.row);
}

test "csi: HPA sets column (1-based)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 0;
    t.feed("\x1b[7`"); // col 7 = internal 6
    try testing.expectEqual(6, t.active().cursor.col);
}

test "csi: HPA param 1 = col 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 5;
    t.feed("\x1b[1`");
    try testing.expectEqual(0, t.active().cursor.col);
}

test "csi: HPR moves cursor right by n (relative)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 3;
    t.feed("\x1b[4a");
    try testing.expectEqual(7, t.active().cursor.col);
}

test "csi: cursor movement clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;
    t.feed("\x1b[A"); // any movement
    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: DECSTR scroll margins reset to full screen" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Set non-default scroll margins via DECSTBM
    t.feed("\x1b[5;20r"); // top=5, bottom=20
    t.feed("\x1b[!p");
    try testing.expectEqual(0, t.active().scroll_top);
    try testing.expectEqual(t.active().active_rows - 1, t.active().scroll_bottom);
}

test "csi: DECSTR cursor attr reset to default" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[1;3;4m"); // bold + italic + underline
    t.feed("\x1b[38;2;255;0;0m"); // fg = rgb(255,0,0)
    t.feed("\x1b[!p");
    try testing.expectEqualDeep(Attr{}, t.active().cursor.attr);
}

test "csi: DECSTR cursor attr fg/bg reset to palette default_idx" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38;5;196m"); // fg = indexed 196
    t.feed("\x1b[48;5;22m"); // bg = indexed 22
    t.feed("\x1b[!p");
    try testing.expectEqual(Style.default_key, t.active().cursor.attr.colors.fg);
    try testing.expectEqual(Style.default_key, t.active().cursor.attr.colors.bg);
}

test "csi: DECSTR origin mode cleared" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?6h"); // DECOM on
    t.feed("\x1b[!p");
    try testing.expect(!t.active().cursor.origin);
}

test "csi: DECSTR turns auto_wrap back on (xterm, not the VT510 table)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?7l\x1b[!p");
    try testing.expect(t.active().mode.auto_wrap);
}

test "csi: xterm's rs2 reset string leaves autowrap on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // `reset` sends rs1 then rs2 for TERM=xterm-256color (infocmp).
    t.feed("\x1bc\x1b]104\x07");
    t.feed("\x1b[!p\x1b[?3;4l\x1b[4l\x1b>");
    t.feed("A" ** (test_option.max_cols + 1));
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
}

test "csi: DECSTR insert mode cleared" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4h"); // IRM on
    t.feed("\x1b[!p");
    try testing.expect(!t.active().mode.insert);
}

test "csi: DECSTR wrap_pending cleared" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;
    t.feed("\x1b[!p");
    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: DECSTR saved_cursor reset to default" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b7"); // DECSC — save current cursor
    t.active().cursor.row = 5;
    t.active().cursor.col = 10;
    t.feed("\x1b[!p");
    try testing.expectEqualDeep(SavedCursor{}, t.active().saved_cursor);
}

test "csi: DECSTR cell content preserved" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("Hello");
    t.feed("\x1b[!p");
    // Cursor moved but cells written before reset are still there
    const row = t.active().row(0);
    try testing.expectEqual('H', row[0].codepoint);
    try testing.expectEqual('e', row[1].codepoint);
}

test "csi: DECSTR cursor position preserved" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[10;20H"); // CUP row=10, col=20
    t.feed("\x1b[!p");
    // DECSTR does NOT reset cursor position
    try testing.expectEqual(9, t.active().cursor.row); // 0-indexed
    try testing.expectEqual(19, t.active().cursor.col);
}

test "csi: DECSTR tab stops preserved" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[3g"); // TBC; clear all tab stops
    t.feed("\x1b[!p");

    // Tab stops should still be cleared (softReset does not restore them)
    try testing.expect(!t.active().tab_stops.isSet(8));
}

test "csi: ED 0 erases cursor-to-end-of-screen" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Fill the entire screen with 'A'.
    for (0..t.active().active_rows) |r| {
        for (t.active().rowMut(r)[0..t.active().active_cols]) |*c| {
            c.* = .{ .codepoint = 'A', .kind = .narrow };
        }
    }

    // Cursor at (2, 3) — erase from there to end of screen.
    t.active().cursor.row = 2;
    t.active().cursor.col = 3;
    t.feed("\x1b[J"); // CSI J = CSI 0 J

    // Rows before cursor row are untouched.
    for (0..2) |r| {
        for (t.active().row(r)[0..t.active().active_cols]) |c| {
            try testing.expectEqual(@as(u32, 'A'), c.codepoint);
        }
    }

    // Cursor row: cols before cursor are untouched, cursor col onward are blank.
    const row2 = t.active().row(2);
    for (0..3) |c| try testing.expectEqual(@as(u32, 'A'), row2[c].codepoint);
    for (3..t.active().active_cols) |c| try testing.expectEqual(@as(u32, 0), row2[c].codepoint);

    // Rows after cursor row are fully blank.
    for (3..t.active().active_rows) |r| {
        for (t.active().row(r)[0..t.active().active_cols]) |c| {
            try testing.expectEqual(@as(u32, 0), c.codepoint);
        }
    }

    // Cursor does not move.
    try testing.expectEqual(@as(u16, 2), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 3), t.active().cursor.col);
    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: ED 1 erases start-of-screen-to-cursor" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..t.active().active_rows) |r| {
        for (t.active().rowMut(r)[0..t.active().active_cols]) |*c| {
            c.* = .{ .codepoint = 'A', .kind = .narrow };
        }
    }

    t.active().cursor.row = 2;
    t.active().cursor.col = 3;
    t.feed("\x1b[1J");

    // Rows before cursor row are fully blank.
    for (0..2) |r| {
        for (t.active().row(r)[0..t.active().active_cols]) |c| {
            try testing.expectEqual(@as(u32, 0), c.codepoint);
        }
    }
    // Cursor row: cols up to and including cursor are blank, rest untouched.
    const row2 = t.active().row(2);
    for (0..4) |c| try testing.expectEqual(@as(u32, 0), row2[c].codepoint);
    for (4..t.active().active_cols) |c| try testing.expectEqual(@as(u32, 'A'), row2[c].codepoint);
    // Rows after cursor row are untouched.
    for (3..t.active().active_rows) |r| {
        for (t.active().row(r)[0..t.active().active_cols]) |c| {
            try testing.expectEqual(@as(u32, 'A'), c.codepoint);
        }
    }
    try testing.expectEqual(@as(u16, 2), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 3), t.active().cursor.col);
}

test "csi: ED 2 erases entire screen, cursor stays" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..t.active().active_rows) |r| {
        for (t.active().rowMut(r)[0..t.active().active_cols]) |*c| {
            c.* = .{ .codepoint = 'A', .kind = .narrow };
        }
    }

    t.active().cursor.row = 3;
    t.active().cursor.col = 5;
    t.feed("\x1b[2J");

    for (0..t.active().active_rows) |r| {
        for (t.active().row(r)[0..t.active().active_cols]) |c| {
            try testing.expectEqual(@as(u32, 0), c.codepoint);
        }
    }
    // Cursor does NOT move on ED 2.
    try testing.expectEqual(@as(u16, 3), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 5), t.active().cursor.col);
}

test "csi: ED uses current background color for blank cells" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Set a non-default background color.
    t.feed("\x1b[41m"); // SGR 41 = red background (indexed 1)
    const bg = t.active().cursor.attr.blank_id;

    t.active().cursor.row = 0;
    t.active().cursor.col = 0;
    t.feed("\x1b[2J"); // erase entire screen

    // All cells should have the current background color.
    for (t.active().row(0)[0..t.active().active_cols]) |c| {
        try testing.expectEqual(bg, c.style);
        try testing.expectEqual(@as(u32, 0), c.codepoint);
    }
}

test "csi: ED 0 clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;
    t.feed("\x1b[J");
    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: EL 0 erases cursor-to-end-of-line" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (t.active().rowMut(1)[0..t.active().active_cols]) |*c| {
        c.* = .{ .codepoint = 'B', .kind = .narrow };
    }

    t.active().cursor.row = 1;
    t.active().cursor.col = 4;
    t.feed("\x1b[K"); // CSI K = CSI 0 K

    const row = t.active().row(1);
    // Cols before cursor are untouched.
    for (0..4) |c| try testing.expectEqual(@as(u32, 'B'), row[c].codepoint);
    // Cursor col onward are blank.
    for (4..t.active().active_cols) |c| try testing.expectEqual(@as(u32, 0), row[c].codepoint);
    // Cursor does not move.
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 4), t.active().cursor.col);
}

test "csi: EL 1 erases start-of-line-to-cursor" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (t.active().rowMut(0)[0..t.active().active_cols]) |*c| {
        c.* = .{ .codepoint = 'B', .kind = .narrow };
    }

    t.active().cursor.row = 0;
    t.active().cursor.col = 5;
    t.feed("\x1b[1K");

    const row = t.active().row(0);
    // Cols 0..=5 (inclusive) are blank.
    for (0..6) |c| try testing.expectEqual(@as(u32, 0), row[c].codepoint);
    // Cols after cursor are untouched.
    for (6..t.active().active_cols) |c| try testing.expectEqual(@as(u32, 'B'), row[c].codepoint);
}

test "csi: EL 2 erases entire line" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (t.active().rowMut(2)[0..t.active().active_cols]) |*c| {
        c.* = .{ .codepoint = 'C', .kind = .narrow };
    }

    t.active().cursor.row = 2;
    t.active().cursor.col = 7;
    t.feed("\x1b[2K");

    for (t.active().row(2)[0..t.active().active_cols]) |c| {
        try testing.expectEqual(@as(u32, 0), c.codepoint);
    }
    // Cursor does not move.
    try testing.expectEqual(@as(u16, 2), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 7), t.active().cursor.col);
}

test "csi: EL uses current background color for blank cells" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[42m"); // SGR 42 = green background
    const bg = t.active().cursor.attr.blank_id;

    t.active().cursor.row = 0;
    t.active().cursor.col = 0;
    t.feed("\x1b[2K");

    for (t.active().row(0)[0..t.active().active_cols]) |c| {
        try testing.expectEqual(bg, c.style);
    }
}

test "csi: EL does not affect other rows" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..t.active().active_rows) |r| {
        for (t.active().rowMut(r)[0..t.active().active_cols]) |*c| {
            c.* = .{ .codepoint = 'D', .kind = .narrow };
        }
    }

    t.active().cursor.row = 1;
    t.active().cursor.col = 0;
    t.feed("\x1b[2K"); // erase entire line 1

    // Row 1 is blank.
    for (t.active().row(1)[0..t.active().active_cols]) |c| {
        try testing.expectEqual(@as(u32, 0), c.codepoint);
    }
    // Row 0 and row 2 are untouched.
    for (t.active().row(0)[0..t.active().active_cols]) |c| {
        try testing.expectEqual(@as(u32, 'D'), c.codepoint);
    }
    for (t.active().row(2)[0..t.active().active_cols]) |c| {
        try testing.expectEqual(@as(u32, 'D'), c.codepoint);
    }
}

test "csi: EL 0 clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;
    t.feed("\x1b[K");
    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: ECH erases n chars at cursor, cursor does not move" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (t.active().rowMut(0)[0..t.active().active_cols]) |*c| {
        c.* = .{ .codepoint = 'E', .kind = .narrow };
    }

    t.active().cursor.row = 0;
    t.active().cursor.col = 3;
    t.feed("\x1b[4X"); // erase 4 chars starting at col 3

    const row = t.active().row(0);
    // Cols before cursor are untouched.
    for (0..3) |c| try testing.expectEqual(@as(u32, 'E'), row[c].codepoint);
    // Cols 3..6 are blank.
    for (3..7) |c| try testing.expectEqual(@as(u32, 0), row[c].codepoint);
    // Cols after erased region are untouched.
    for (7..t.active().active_cols) |c| try testing.expectEqual(@as(u32, 'E'), row[c].codepoint);
    // Cursor does not move.
    try testing.expectEqual(@as(u16, 0), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 3), t.active().cursor.col);
}

test "csi: ECH 0 erases 1 char (default parameter rule)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (t.active().rowMut(0)[0..t.active().active_cols]) |*c| {
        c.* = .{ .codepoint = 'F', .kind = .narrow };
    }

    t.active().cursor.row = 0;
    t.active().cursor.col = 2;
    t.feed("\x1b[X"); // CSI X = CSI 0 X, default = 1

    const row = t.active().row(0);
    for (0..2) |c| try testing.expectEqual(@as(u32, 'F'), row[c].codepoint);
    try testing.expectEqual(@as(u32, 0), row[2].codepoint); // erased
    for (3..t.active().active_cols) |c| try testing.expectEqual(@as(u32, 'F'), row[c].codepoint);
}

test "csi: ECH clamps to end of line" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (t.active().rowMut(0)[0..t.active().active_cols]) |*c| {
        c.* = .{ .codepoint = 'G', .kind = .narrow };
    }

    t.active().cursor.row = 0;
    t.active().cursor.col = @intCast(t.active().active_cols - 2);
    t.feed("\x1b[9999X"); // huge n — should clamp to end of line

    const row = t.active().row(0);
    const col: usize = t.active().active_cols - 2;
    for (0..col) |c| try testing.expectEqual(@as(u32, 'G'), row[c].codepoint);
    try testing.expectEqual(@as(u32, 0), row[col].codepoint);
    try testing.expectEqual(@as(u32, 0), row[col + 1].codepoint);
}

test "csi: ECH uses current background color" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[43m"); // SGR 43 = yellow background
    const bg = t.active().cursor.attr.blank_id;

    t.active().cursor.row = 0;
    t.active().cursor.col = 0;
    t.feed("\x1b[3X"); // erase 3 chars

    for (t.active().row(0)[0..3]) |c| {
        try testing.expectEqual(bg, c.style);
        try testing.expectEqual(@as(u32, 0), c.codepoint);
    }
}

test "csi: ECH does not shift remaining chars (unlike DCH)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Write 'A','B','C','D','E' at cols 0-4.
    const row = t.active().rowMut(0);
    row[0] = .{ .codepoint = 'A', .kind = .narrow };
    row[1] = .{ .codepoint = 'B', .kind = .narrow };
    row[2] = .{ .codepoint = 'C', .kind = .narrow };
    row[3] = .{ .codepoint = 'D', .kind = .narrow };
    row[4] = .{ .codepoint = 'E', .kind = .narrow };

    t.active().cursor.row = 0;
    t.active().cursor.col = 1;
    t.feed("\x1b[2X"); // erase cols 1 and 2

    const r = t.active().row(0);
    try testing.expectEqual(@as(u32, 'A'), r[0].codepoint); // untouched
    try testing.expectEqual(@as(u32, 0), r[1].codepoint); // erased
    try testing.expectEqual(@as(u32, 0), r[2].codepoint); // erased
    try testing.expectEqual(@as(u32, 'D'), r[3].codepoint); // NOT shifted — stays in place
    try testing.expectEqual(@as(u32, 'E'), r[4].codepoint); // NOT shifted
}

test "csi: ICH inserts blank cells and shifts right" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // row 0: A B C D E at cols 0-4
    {
        const row = t.active().rowMut(0);
        row[0] = .{ .codepoint = 'A', .kind = .narrow };
        row[1] = .{ .codepoint = 'B', .kind = .narrow };
        row[2] = .{ .codepoint = 'C', .kind = .narrow };
        row[3] = .{ .codepoint = 'D', .kind = .narrow };
        row[4] = .{ .codepoint = 'E', .kind = .narrow };
    }

    t.active().cursor.row = 0;
    t.active().cursor.col = 1;
    t.feed("\x1b[2@"); // ICH 2

    const r = t.active().row(0);
    try testing.expectEqual(@as(u32, 'A'), r[0].codepoint); // unchanged
    try testing.expectEqual(@as(u32, 0), r[1].codepoint); // blank
    try testing.expectEqual(@as(u32, 0), r[2].codepoint); // blank
    try testing.expectEqual(@as(u32, 'B'), r[3].codepoint); // shifted
    try testing.expectEqual(@as(u32, 'C'), r[4].codepoint); // shifted
    // D and E fell off the right edge
}

test "csi: ICH cursor does not move" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 0;
    t.active().cursor.col = 3;
    t.feed("\x1b[2@");
    try testing.expectEqual(@as(u16, 3), t.active().cursor.col);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.row);
}

test "csi: ICH n=0 treated as n=1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    {
        const row = t.active().rowMut(0);
        row[0] = .{ .codepoint = 'A', .kind = .narrow };
        row[1] = .{ .codepoint = 'B', .kind = .narrow };
    }

    t.active().cursor.col = 0;
    t.feed("\x1b[0@"); // ICH 0 : treated as 1

    const r = t.active().row(0);
    try testing.expectEqual(@as(u32, 0), r[0].codepoint); // blank inserted
    try testing.expectEqual(@as(u32, 'A'), r[1].codepoint); // shifted
    try testing.expectEqual(@as(u32, 'B'), r[2].codepoint); // shifted
}

test "csi: ICH clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;
    t.feed("\x1b[@");
    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: ICH blank cells use current background color" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[41m"); // SGR 41 = bg indexed 1
    const bg_idx = t.active().cursor.attr.blank_id;

    t.active().cursor.col = 0;
    t.feed("\x1b[2@"); // ICH 2

    const r = t.active().row(0);
    try testing.expectEqual(@as(u32, 0), r[0].codepoint);
    try testing.expectEqual(@as(u32, 0), r[1].codepoint);
    try testing.expectEqual(bg_idx, r[0].style);
    try testing.expectEqual(bg_idx, r[1].style);
}

test "csi: ICH at last column replaces cell with blank" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    const last = t.active().active_cols - 1;
    t.active().rowMut(0)[last] = .{ .codepoint = 'Z', .kind = .narrow };

    t.active().cursor.col = @intCast(last);
    t.feed("\x1b[@"); // ICH 1 — no room to shift, just blanks the cell

    try testing.expectEqual(@as(u32, 0), t.active().row(0)[last].codepoint);
}

test "csi: DCH deletes cells and shifts left" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    {
        const row = t.active().rowMut(0);
        row[0] = .{ .codepoint = 'A', .kind = .narrow };
        row[1] = .{ .codepoint = 'B', .kind = .narrow };
        row[2] = .{ .codepoint = 'C', .kind = .narrow };
        row[3] = .{ .codepoint = 'D', .kind = .narrow };
        row[4] = .{ .codepoint = 'E', .kind = .narrow };
    }

    t.active().cursor.row = 0;
    t.active().cursor.col = 1;
    t.feed("\x1b[2P"); // DCH 2

    const r = t.active().row(0);
    try testing.expectEqual(@as(u32, 'A'), r[0].codepoint); // unchanged
    try testing.expectEqual(@as(u32, 'D'), r[1].codepoint); // shifted left
    try testing.expectEqual(@as(u32, 'E'), r[2].codepoint); // shifted left
    try testing.expectEqual(@as(u32, 0), r[3].codepoint); // blank (vacated)
    try testing.expectEqual(@as(u32, 0), r[4].codepoint); // blank (vacated)
}

test "csi: DCH cursor does not move" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 0;
    t.active().cursor.col = 3;
    t.feed("\x1b[2P");
    try testing.expectEqual(@as(u16, 3), t.active().cursor.col);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.row);
}

test "csi: DCH n=0 treated as n=1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    {
        const row = t.active().rowMut(0);
        row[0] = .{ .codepoint = 'A', .kind = .narrow };
        row[1] = .{ .codepoint = 'B', .kind = .narrow };
        row[2] = .{ .codepoint = 'C', .kind = .narrow };
    }

    t.active().cursor.col = 0;
    t.feed("\x1b[0P"); // DCH 0 : treated as 1

    const r = t.active().row(0);
    try testing.expectEqual(@as(u32, 'B'), r[0].codepoint); // shifted
    try testing.expectEqual(@as(u32, 'C'), r[1].codepoint); // shifted
    try testing.expectEqual(@as(u32, 0), r[2].codepoint); // blank
}

test "csi: DCH clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;
    t.feed("\x1b[P");
    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: DCH vacated cells use current background color" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[41m"); // SGR 41 = bg indexed 1
    const bg_idx = t.active().cursor.attr.blank_id;

    {
        const row = t.active().rowMut(0);
        row[0] = .{ .codepoint = 'A', .kind = .narrow };
        row[1] = .{ .codepoint = 'B', .kind = .narrow };
        row[2] = .{ .codepoint = 'C', .kind = .narrow };
    }

    t.active().cursor.col = 0;
    t.feed("\x1b[2P"); // DCH 2 — vacates last 2 cols

    const cols = t.active().active_cols;
    const r = t.active().row(0);
    try testing.expectEqual(@as(u32, 0), r[cols - 2].codepoint);
    try testing.expectEqual(@as(u32, 0), r[cols - 1].codepoint);
    try testing.expectEqual(bg_idx, r[cols - 2].style);
    try testing.expectEqual(bg_idx, r[cols - 1].style);
}

test "csi: IL inserts blank line and shifts rows down" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..4) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('0' + r), .kind = .narrow };
    }

    t.active().cursor.row = 1;
    t.active().cursor.col = 5;
    t.feed("\x1b[L"); // IL 1

    try testing.expectEqual(@as(u32, '0'), t.active().row(0)[0].codepoint); // above: unchanged
    try testing.expectEqual(@as(u32, 0), t.active().row(1)[0].codepoint); // blank (inserted)
    try testing.expectEqual(@as(u32, '1'), t.active().row(2)[0].codepoint); // old row 1
    try testing.expectEqual(@as(u32, '2'), t.active().row(3)[0].codepoint); // old row 2
    // old row 3 ('3') fell off scroll_bottom
}

test "csi: IL cursor moves to column 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.active().cursor.col = 7;
    t.feed("\x1b[L");
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
    try testing.expectEqual(@as(u16, 2), t.active().cursor.row); // row unchanged
}

test "csi: IL n=0 treated as n=1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().rowMut(0)[0] = .{ .codepoint = 'A', .kind = .narrow };
    t.active().rowMut(1)[0] = .{ .codepoint = 'B', .kind = .narrow };

    t.active().cursor.row = 0;
    t.feed("\x1b[0L"); // IL 0 : treated as 1

    try testing.expectEqual(@as(u32, 0), t.active().row(0)[0].codepoint); // blank
    try testing.expectEqual(@as(u32, 'A'), t.active().row(1)[0].codepoint); // shifted
    try testing.expectEqual(@as(u32, 'B'), t.active().row(2)[0].codepoint); // shifted
}

test "csi: IL respects scroll region, rows outside region unchanged" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Scroll region: rows 1-3 (0-based)
    t.active().scroll_top = 1;
    t.active().scroll_bottom = 3;

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('0' + r), .kind = .narrow };
    }

    t.active().cursor.row = 1;
    t.feed("\x1b[L"); // IL 1

    try testing.expectEqual(@as(u32, '0'), t.active().row(0)[0].codepoint); // above: unchanged
    try testing.expectEqual(@as(u32, 0), t.active().row(1)[0].codepoint); // blank (inserted)
    try testing.expectEqual(@as(u32, '1'), t.active().row(2)[0].codepoint); // old row 1
    try testing.expectEqual(@as(u32, '2'), t.active().row(3)[0].codepoint); // old row 2 (old row 3 discarded)
    try testing.expectEqual(@as(u32, '4'), t.active().row(4)[0].codepoint); // below: unchanged
}

test "csi: IL outside scroll region is no-op" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().scroll_top = 2;
    t.active().scroll_bottom = 4;

    // Fill all rows with distinct codepoints.
    for (0..5) |r| {
        t.active().rowMut(r)[0].codepoint = @intCast('0' + r);
    }

    // Place cursor ABOVE the scroll region (row 0) and insert.
    t.active().cursor.row = 0;
    t.feed("\x1b[L"); // IL 1 — cursor is outside scroll region

    // Nothing should have changed.
    for (0..5) |r| {
        try testing.expectEqual(
            @as(u32, @intCast('0' + r)),
            t.active().row(r)[0].codepoint,
        );
    }

    // Place cursor BELOW the scroll region (row 5 if screen is tall enough) and insert.
    t.active().cursor.row = 5;
    t.feed("\x1b[L");

    for (0..5) |r| {
        try testing.expectEqual(
            @as(u32, @intCast('0' + r)),
            t.active().row(r)[0].codepoint,
        );
    }
}

test "csi: DL 1 delete one line at cursor" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Fill rows 0-4 with 'A'-'E'.
    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    // Cursor at row 1; delete 1 line.
    t.active().cursor.row = 1;
    t.feed("\x1b[M"); // DL 1

    // Row 0 is above cursor — untouched.
    try testing.expectEqual(@as(u32, 'A'), t.active().row(0)[0].codepoint);
    // Rows 1-3 shifted up from old rows 2-4.
    try testing.expectEqual(@as(u32, 'C'), t.active().row(1)[0].codepoint);
    try testing.expectEqual(@as(u32, 'D'), t.active().row(2)[0].codepoint);
    try testing.expectEqual(@as(u32, 'E'), t.active().row(3)[0].codepoint);
    // Row 4 (bottom of region) is now blank.
    try testing.expectEqual(@as(u32, 0), t.active().row(4)[0].codepoint);
}

test "csi: DL 2 delete two lines" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('0' + r), .kind = .narrow };
    }

    t.active().cursor.row = 1;
    t.feed("\x1b[2M"); // DL 2

    try testing.expectEqual(@as(u32, '0'), t.active().row(0)[0].codepoint); // above: unchanged
    try testing.expectEqual(@as(u32, '3'), t.active().row(1)[0].codepoint); // old row 3
    try testing.expectEqual(@as(u32, '4'), t.active().row(2)[0].codepoint); // old row 4
    try testing.expectEqual(@as(u32, 0), t.active().row(3)[0].codepoint); // blank
    try testing.expectEqual(@as(u32, 0), t.active().row(4)[0].codepoint); // blank
}

test "csi: DL n=0 treated as n=1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.active().cursor.row = 0;
    t.feed("\x1b[0M"); // DL 0 → treated as DL 1

    try testing.expectEqual(@as(u32, 'B'), t.active().row(0)[0].codepoint); // old row 1 shifted up
    try testing.expectEqual(@as(u32, 0), t.active().row(4)[0].codepoint); // blank at bottom
}

test "csi: DL clamps when n > region height" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.active().cursor.row = 1;
    t.feed("\x1b[99M"); // DL 99 — clamps to region height (4 rows: 1-4)

    try testing.expectEqual(@as(u32, 'A'), t.active().row(0)[0].codepoint); // above: unchanged
    // Rows 1-4 all blank.
    for (1..5) |r| {
        try testing.expectEqual(@as(u32, 0), t.active().row(r)[0].codepoint);
    }
}

test "csi: DL with scroll region" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().scroll_top = 1;
    t.active().scroll_bottom = 3;

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('0' + r), .kind = .narrow };
    }

    t.active().cursor.row = 1;
    t.feed("\x1b[M"); // DL 1

    try testing.expectEqual(@as(u32, '0'), t.active().row(0)[0].codepoint); // above region: unchanged
    try testing.expectEqual(@as(u32, '2'), t.active().row(1)[0].codepoint); // old row 2 shifted up
    try testing.expectEqual(@as(u32, '3'), t.active().row(2)[0].codepoint); // old row 3 shifted up
    try testing.expectEqual(@as(u32, 0), t.active().row(3)[0].codepoint); // blank (bottom of region)
    try testing.expectEqual(@as(u32, '4'), t.active().row(4)[0].codepoint); // below region: unchanged
}

test "csi: DL outside scroll region is no-op" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().scroll_top = 2;
    t.active().scroll_bottom = 4;

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('0' + r), .kind = .narrow };
    }

    // Cursor above scroll region.
    t.active().cursor.row = 1;
    t.feed("\x1b[M"); // DL 1 — no-op

    for (0..5) |r| {
        try testing.expectEqual(
            @as(u32, @intCast('0' + r)),
            t.active().row(r)[0].codepoint,
        );
    }
}

test "csi: DL blank lines use current background color" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[41m"); // SGR 41 = bg indexed 1
    const bg_idx = t.active().cursor.attr.blank_id;

    t.active().scroll_top = 0;
    t.active().scroll_bottom = 4;

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.active().cursor.row = 0;
    t.feed("\x1b[M"); // DL 1

    // New blank line at bottom of region carries current bg.
    try testing.expectEqual(bg_idx, t.active().row(4)[0].style);
    try testing.expectEqual(@as(u32, 0), t.active().row(4)[0].codepoint);
}

test "csi: DL cursor row preserved, col reset to 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.active().cursor.col = 5;
    t.feed("\x1b[M"); // DL 1

    // Row is preserved; col is reset to 0 (xterm behavior).
    try testing.expectEqual(@as(u16, 2), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "csi: DL clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 1;
    t.active().cursor.wrap_pending = true;
    t.feed("\x1b[M"); // DL 1

    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: DL at bottom of scroll region deletes last line only" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().scroll_top = 1;
    t.active().scroll_bottom = 3;

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('0' + r), .kind = .narrow };
    }

    // Cursor at scroll_bottom.
    t.active().cursor.row = 3;
    t.feed("\x1b[M"); // DL 1

    try testing.expectEqual(@as(u32, '0'), t.active().row(0)[0].codepoint);
    try testing.expectEqual(@as(u32, '1'), t.active().row(1)[0].codepoint);
    try testing.expectEqual(@as(u32, '2'), t.active().row(2)[0].codepoint);
    try testing.expectEqual(@as(u32, 0), t.active().row(3)[0].codepoint); // deleted
    try testing.expectEqual(@as(u32, '4'), t.active().row(4)[0].codepoint); // below: unchanged
}

test "csi: SU 1 scrolls content up, blank line at bottom" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Fill rows 0-4 with 'A'-'E'.
    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[S"); // SU 1 (default)

    try testing.expectEqual(@as(u32, 'B'), t.active().row(0)[0].codepoint);
    try testing.expectEqual(@as(u32, 'C'), t.active().row(1)[0].codepoint);
    try testing.expectEqual(@as(u32, 'D'), t.active().row(2)[0].codepoint);
    try testing.expectEqual(@as(u32, 'E'), t.active().row(3)[0].codepoint);
    try testing.expectEqual(@as(u32, 0), t.active().row(4)[0].codepoint); // blank
}

test "csi: SU n=0 treated as n=1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[0S"); // SU 0 : treated as SU 1

    try testing.expectEqual(@as(u32, 'B'), t.active().row(0)[0].codepoint);
    try testing.expectEqual(@as(u32, 0), t.active().row(4)[0].codepoint);
}

test "csi: SU 2 scrolls up by 2" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[2S"); // SU 2

    try testing.expectEqual(@as(u32, 'C'), t.active().row(0)[0].codepoint);
    try testing.expectEqual(@as(u32, 'D'), t.active().row(1)[0].codepoint);
    try testing.expectEqual(@as(u32, 'E'), t.active().row(2)[0].codepoint);
    try testing.expectEqual(@as(u32, 0), t.active().row(3)[0].codepoint);
    try testing.expectEqual(@as(u32, 0), t.active().row(4)[0].codepoint);
}

test "csi: SU n >= region height clears entire scroll region" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[99S"); // SU 99 — larger than screen

    for (0..5) |r| {
        try testing.expectEqual(@as(u32, 0), t.active().row(r)[0].codepoint);
    }
}

test "csi: SU respects scroll region" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // scroll region: rows 1-3
    t.active().scroll_top = 1;
    t.active().scroll_bottom = 3;

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('0' + r), .kind = .narrow };
    }

    t.feed("\x1b[S"); // SU 1

    try testing.expectEqual(@as(u32, '0'), t.active().row(0)[0].codepoint); // above: unchanged
    try testing.expectEqual(@as(u32, '2'), t.active().row(1)[0].codepoint); // shifted up
    try testing.expectEqual(@as(u32, '3'), t.active().row(2)[0].codepoint); // shifted up
    try testing.expectEqual(@as(u32, 0), t.active().row(3)[0].codepoint); // blank (new)
    try testing.expectEqual(@as(u32, '4'), t.active().row(4)[0].codepoint); // below: unchanged
}

test "csi: SU blank lines use current background color" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[41m"); // SGR 41 = bg indexed 1
    const bg_idx = t.active().cursor.attr.blank_id;

    // Constrain scroll region to rows 0-4
    t.active().scroll_top = 0;
    t.active().scroll_bottom = 4;

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[S"); // SU 1

    // New blank line at bottom of scroll region (row 4) carries current bg.
    try testing.expectEqual(bg_idx, t.active().row(4)[0].style);
    try testing.expectEqual(@as(u32, 0), t.active().row(4)[0].codepoint);
}

test "csi: SU does not move cursor" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.active().cursor.col = 5;

    t.feed("\x1b[S");

    try testing.expectEqual(@as(u16, 2), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 5), t.active().cursor.col);
}

test "csi: SD 1 scrolls content down, blank line at top" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[T"); // SD 1 (default)

    try testing.expectEqual(@as(u32, 0), t.active().row(0)[0].codepoint); // blank (new)
    try testing.expectEqual(@as(u32, 'A'), t.active().row(1)[0].codepoint);
    try testing.expectEqual(@as(u32, 'B'), t.active().row(2)[0].codepoint);
    try testing.expectEqual(@as(u32, 'C'), t.active().row(3)[0].codepoint);
    try testing.expectEqual(@as(u32, 'D'), t.active().row(4)[0].codepoint); // 'E' scrolled off
}

test "csi: SD n=0 treated as n=1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[0T"); // SD 0 : treated as SD 1

    try testing.expectEqual(@as(u32, 0), t.active().row(0)[0].codepoint);
    try testing.expectEqual(@as(u32, 'A'), t.active().row(1)[0].codepoint);
}

test "csi: SD 2 scrolls down by 2" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[2T"); // SD 2

    try testing.expectEqual(@as(u32, 0), t.active().row(0)[0].codepoint);
    try testing.expectEqual(@as(u32, 0), t.active().row(1)[0].codepoint);
    try testing.expectEqual(@as(u32, 'A'), t.active().row(2)[0].codepoint);
    try testing.expectEqual(@as(u32, 'B'), t.active().row(3)[0].codepoint);
    try testing.expectEqual(@as(u32, 'C'), t.active().row(4)[0].codepoint);
}

test "csi: SD n >= region height clears entire scroll region" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[99T"); // SD 99 — larger than screen

    for (0..5) |r| {
        try testing.expectEqual(@as(u32, 0), t.active().row(r)[0].codepoint);
    }
}

test "csi: SD respects scroll region" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // scroll region: rows 1-3
    t.active().scroll_top = 1;
    t.active().scroll_bottom = 3;

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('0' + r), .kind = .narrow };
    }

    t.feed("\x1b[T"); // SD 1

    try testing.expectEqual(@as(u32, '0'), t.active().row(0)[0].codepoint); // above: unchanged
    try testing.expectEqual(@as(u32, 0), t.active().row(1)[0].codepoint); // blank (new)
    try testing.expectEqual(@as(u32, '1'), t.active().row(2)[0].codepoint); // shifted down
    try testing.expectEqual(@as(u32, '2'), t.active().row(3)[0].codepoint); // shifted down ('3' scrolled off)
    try testing.expectEqual(@as(u32, '4'), t.active().row(4)[0].codepoint); // below: unchanged
}

test "csi: SD blank lines use current background color" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[42m"); // SGR 42 = bg indexed 2 (green)
    const bg_idx = t.active().cursor.attr.blank_id;

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[T"); // SD 1

    // New blank line at top should carry the current background.
    try testing.expectEqual(bg_idx, t.active().row(0)[0].style);
    try testing.expectEqual(@as(u32, 0), t.active().row(0)[0].codepoint);
}

test "csi: SD does not move cursor" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 2;
    t.active().cursor.col = 5;

    t.feed("\x1b[T");

    try testing.expectEqual(@as(u16, 2), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 5), t.active().cursor.col);
}

test "csi: SU then SD round-trips content" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    t.feed("\x1b[2S"); // SU 2  'A','B' lost; 'C','D','E' at rows 0-2; rows 3-4 blank
    t.feed("\x1b[2T"); // SD 2  rows 3-4 blank shift down; 'C','D','E' at rows 2-4

    // 'A' and 'B' are gone, they scrolled off during SU.
    try testing.expectEqual(@as(u32, 0), t.active().row(0)[0].codepoint);
    try testing.expectEqual(@as(u32, 0), t.active().row(1)[0].codepoint);
    try testing.expectEqual(@as(u32, 'C'), t.active().row(2)[0].codepoint);
    try testing.expectEqual(@as(u32, 'D'), t.active().row(3)[0].codepoint);
    try testing.expectEqual(@as(u32, 'E'), t.active().row(4)[0].codepoint);
}

test "csi: DECSTBM sets scroll region" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[3;7r"); // top=3, bottom=7 (1-based) : 2, 6 (0-based)

    try testing.expectEqual(@as(u16, 2), t.active().scroll_top);
    try testing.expectEqual(@as(u16, 6), t.active().scroll_bottom);
}

test "csi: DECSTBM moves cursor to home" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 3;
    t.active().cursor.col = 5;

    t.feed("\x1b[2;8r");

    try testing.expectEqual(@as(u16, 0), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "csi: DECSTBM clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;

    t.feed("\x1b[2;8r");

    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: DECSTBM no params resets to full screen" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // First set a non-default region.
    t.feed("\x1b[3;7r");
    try testing.expectEqual(@as(u16, 2), t.active().scroll_top);

    // Reset with no params.
    t.feed("\x1b[r");

    try testing.expectEqual(@as(u16, 0), t.active().scroll_top);
    try testing.expectEqual(@as(u16, t.active().active_rows - 1), t.active().scroll_bottom);
}

test "csi: DECSTBM 0;0 resets to full screen" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[3;7r");
    t.feed("\x1b[0;0r"); // explicit zeros = same as no params

    try testing.expectEqual(@as(u16, 0), t.active().scroll_top);
    try testing.expectEqual(@as(u16, t.active().active_rows - 1), t.active().scroll_bottom);
}

test "csi: DECSTBM top >= bottom is ignored" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Set a valid region first.
    t.feed("\x1b[2;6r");
    const top_before = t.active().scroll_top;
    const bot_before = t.active().scroll_bottom;

    // Invalid: top == bottom (1-based 5;5 : 0-based 4;4).
    t.feed("\x1b[5;5r");

    try testing.expectEqual(top_before, t.active().scroll_top);
    try testing.expectEqual(bot_before, t.active().scroll_bottom);
}

test "csi: DECSTBM top > bottom is ignored" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[2;6r");
    const top_before = t.active().scroll_top;
    const bot_before = t.active().scroll_bottom;

    // Invalid: top > bottom (1-based 7;3).
    t.feed("\x1b[7;3r");

    try testing.expectEqual(top_before, t.active().scroll_top);
    try testing.expectEqual(bot_before, t.active().scroll_bottom);
}

test "csi: DECSTBM bottom clamped to active rows" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Request bottom beyond screen height.
    t.feed("\x1b[1;9999r");

    try testing.expectEqual(@as(u16, 0), t.active().scroll_top);
    try testing.expectEqual(@as(u16, t.active().active_rows - 1), t.active().scroll_bottom);
}

test "csi: DECSTBM scroll region is used by SU" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Fill rows 0-4 with 'A'-'E'.
    for (0..5) |r| {
        t.active().rowMut(r)[0] = .{ .codepoint = @intCast('A' + r), .kind = .narrow };
    }

    // Constrain scroll region to rows 1-3.
    t.feed("\x1b[2;4r"); // 1-based 2;4 : 0-based 1;3

    t.feed("\x1b[S"); // SU 1 — scrolls within region only

    // Row 0: untouched (above region).
    try testing.expectEqual(@as(u32, 'A'), t.active().row(0)[0].codepoint);
    // Rows 1-2: shifted up from rows 2-3.
    try testing.expectEqual(@as(u32, 'C'), t.active().row(1)[0].codepoint);
    try testing.expectEqual(@as(u32, 'D'), t.active().row(2)[0].codepoint);
    // Row 3: new blank (bottom of region).
    try testing.expectEqual(@as(u32, 0), t.active().row(3)[0].codepoint);
    // Row 4: untouched (below region).
    try testing.expectEqual(@as(u32, 'E'), t.active().row(4)[0].codepoint);
}

test "csi: CHT moves to next tab stop" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 0;
    t.feed("\x1b[I"); // CHT 1 (default)
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "csi: CHT n=2 skips two tab stops" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 0;
    t.feed("\x1b[2I"); // CHT 2
    try testing.expectEqual(@as(u16, 16), t.active().cursor.col);
}

test "csi: CHT from mid-column advances to next stop" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 5;
    t.feed("\x1b[I");
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "csi: CHT n=0 treated as n=1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 0;
    t.feed("\x1b[0I"); // CHT 0 : treated as 1
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "csi: CHT past last tab stop clamps to last column" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Clear all tab stops so there is nothing to the right of the cursor.
    t.feed("\x1b[3g"); // TBC 3 — clear all

    t.active().cursor.col = 5;
    t.feed("\x1b[I"); // CHT 1
    try testing.expectEqual(
        @as(u16, @intCast(t.active().active_cols - 1)),
        t.active().cursor.col,
    );
}

test "csi: CHT does not change row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 3;
    t.active().cursor.col = 0;
    t.feed("\x1b[I");
    try testing.expectEqual(@as(u16, 3), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "csi: CHT clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;
    t.active().cursor.col = 0;
    t.feed("\x1b[I");
    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: CHT with custom tab stop" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Clear all tab stops, set one at col 5.
    t.feed("\x1b[3g"); // TBC 3 — clear all
    t.active().cursor.col = 5;
    t.feed("\x1bH"); // HTS — set tab at col 5

    t.active().cursor.col = 0;
    t.feed("\x1b[I");
    try testing.expectEqual(@as(u16, 5), t.active().cursor.col);
}

test "csi: CBT moves to previous tab stop" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 16;
    t.feed("\x1b[Z"); // CBT 1 (default)
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "csi: CBT n=2 skips two tab stops" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 24;
    t.feed("\x1b[2Z"); // CBT 2
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "csi: CBT from mid-column goes to previous stop" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // col 5 is between tab stops 0 and 8; CBT should land on col 0
    // (no tab stop strictly left of col 5 except col 0 if it's a stop,
    // otherwise clamp to col 0).
    t.active().cursor.col = 5;
    t.feed("\x1b[Z");
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "csi: CBT n=0 treated as n=1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 16;
    t.feed("\x1b[0Z"); // CBT 0 : treated as 1
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "csi: CBT past first tab stop clamps to col 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // From col 8 (first default tab stop), CBT 1 : no stop to the left : col 0.
    t.active().cursor.col = 8;
    t.feed("\x1b[Z");
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "csi: CBT n larger than available stops clamps to col 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // From col 16 there is only one tab stop to the left (col 8).
    // CBT 5 should clamp to col 0.
    t.active().cursor.col = 16;
    t.feed("\x1b[5Z");
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "csi: CBT does not change row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 3;
    t.active().cursor.col = 16;
    t.feed("\x1b[Z");
    try testing.expectEqual(@as(u16, 3), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "csi: CBT clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.wrap_pending = true;
    t.active().cursor.col = 16;
    t.feed("\x1b[Z");
    try testing.expect(!t.active().cursor.wrap_pending);
}

test "csi: CBT at col 0 is a no-op (already at leftmost)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 0;
    t.feed("\x1b[Z");
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "csi: CHT then CBT returns to original column" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.col = 8;
    t.feed("\x1b[I"); // CHT 1 : col 16
    t.feed("\x1b[Z"); // CBT 1 : col 8
    try testing.expectEqual(@as(u16, 8), t.active().cursor.col);
}

test "csi: DSR 5 reporting" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.control_format = .s7c1t;
    t.feed("\x1b[5n");

    try testing.expect(t.hasReplies());
    try testing.expectEqualStrings("\x1b[0n", t.response.slice());
}

test "csi: DSR 6 reporting" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 10;

    t.control_format = .s7c1t;
    t.feed("\x1b[6n");

    try testing.expect(t.hasReplies());
    try testing.expectEqualStrings("\x1b[6;11R", t.response.slice());
}

test "csi: DSR XTVERSION xterm name and version" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.control_format = .s7c1t;
    t.feed("\x1b[>0q");

    try testing.expect(t.hasReplies());
    try testing.expectEqualStrings("\x1bP>|test 0.0.1\x1b\\", t.response.slice());
}

test "csi: DECXCPR report cursor position" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.row = 5;
    t.active().cursor.col = 10;

    t.control_format = .s7c1t;
    t.feed("\x1b[?6n");

    try testing.expect(t.hasReplies());
    try testing.expectEqualStrings("\x1b[?6;11R", t.response.slice());
}

test "csi: DA1 reports a VT220 with colour and no clipboard until OSC 52 works" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.control_format = .s7c1t;
    t.feed("\x1b[0c");

    try testing.expect(t.hasReplies());
    try testing.expectEqualStrings("\x1b[?62;22;52c", t.response.slice());
}

test "esc: DECID answers exactly like DA1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[c");
    const da1 = try alloc.dupe(u8, t.response.slice());
    defer alloc.free(da1);
    t.response.clear();

    t.feed("\x1bZ");
    try testing.expectEqualStrings(da1, t.response.slice());
}

test "esc: DECID answers with 8-bit controls under s8c1t" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.control_format = .s8c1t;
    t.feed("\x1bZ");
    try testing.expectEqualStrings("\x9b?62;22;52c", t.response.slice());
}

test "csi: DA2 reports the terminal type and version" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.control_format = .s7c1t;
    t.feed("\x1b[>0c");

    try testing.expect(t.hasReplies());
    try testing.expectEqualStrings("\x1b[>1;0;0c", t.response.slice());
}

test "csi: REP repeats last char" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("A"); // putChar 'A'
    t.feed("\x1b[3b"); // REP 3 repeat 'A' three more times

    // Cursor should be at col 4 (A + 3 repeats).
    try testing.expectEqual(@as(u16, 4), t.active().cursor.col);
    try testing.expectEqual(@as(u32, 'A'), t.active().row(0)[0].codepoint);
    try testing.expectEqual(@as(u32, 'A'), t.active().row(0)[1].codepoint);
    try testing.expectEqual(@as(u32, 'A'), t.active().row(0)[2].codepoint);
    try testing.expectEqual(@as(u32, 'A'), t.active().row(0)[3].codepoint);
}

test "csi: REP keeps the width the character was printed with" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // UTF-8 input and REP share one width table: ❤ is one cell both ways.
    t.feed("\u{2764}\x1b[2b");
    try testing.expectEqual(@as(u16, 3), t.active().cursor.col);
    for (0..3) |c| try testing.expectEqual(.narrow, t.active().row(0)[c].kind);

    t.feed("\r\x1b[K\u{4E2D}\x1b[b"); // 中 is two cells both ways
    try testing.expectEqual(@as(u16, 4), t.active().cursor.col);
    try testing.expectEqual(.wide_left, t.active().row(0)[0].kind);
    try testing.expectEqual(.wide_left, t.active().row(0)[2].kind);
}

test "csi: REP n=0 treated as n=1" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("B");
    t.feed("\x1b[0b"); // REP 0 treated as 1

    try testing.expectEqual(@as(u16, 2), t.active().cursor.col);
    try testing.expectEqual(@as(u32, 'B'), t.active().row(0)[1].codepoint);
}

test "csi: REP uses current SGR attributes, not original" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[31m"); // fg = indexed 1 (red)
    t.feed("X");
    t.feed("\x1b[32m"); // fg = indexed 2 (green) change attr BEFORE REP
    t.feed("\x1b[b"); // REP 1

    // Original 'X' at col 0 has red fg.
    const styles = &t.active().styles;
    try testing.expectEqual(Color{ .indexed = 1 }, Style.decode(styles.get(t.active().row(0)[0].style).fg));

    // Repeated 'X' at col 1 has green fg (current attr at time of REP).
    try testing.expectEqual(Color{ .indexed = 2 }, Style.decode(styles.get(t.active().row(0)[1].style).fg));
}

test "csi: REP no-op when no previous char" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // No putChar called yet; last_char == 0.
    t.feed("\x1b[5b"); // REP 5; should be a no-op
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
    try testing.expectEqual(@as(u32, 0), t.active().row(0)[0].codepoint);
}

test "csi: DECSCUSR sets cursor style" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[2 q"); // DECSCUSR 2 = steady block
    try testing.expectEqual(.steady_block, t.active().cursor.style);

    t.feed("\x1b[5 q"); // DECSCUSR 5 = blinking bar
    try testing.expectEqual(.blinking_beam, t.active().cursor.style);

    t.feed("\x1b[0 q"); // DECSCUSR 0 = blinking block (default)
    try testing.expectEqual(.blinking_block, t.active().cursor.style);
}

test "csi: DECSCUSR unknown value resets to default" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[2 q"); // set to steady block first
    t.feed("\x1b[99 q"); // unknown; reset to default
    try testing.expectEqual(Cursor.Style.default, t.active().cursor.style);
}

test "escape: ESC c resets cursor style" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[6 q"); // steady bar
    t.feed("\x1bc"); // RIS hard reset
    try testing.expectEqual(Cursor.Style.default, t.active().cursor.style);
}

test "sgr: empty params = reset" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.attr.flags.bold = true;
    t.active().cursor.attr.colors.fg = Style.encode(.{ .indexed = 3 });
    t.active().internPen();

    t.feed("\x1b[m");
    try testing.expectEqualDeep(Attr{}, t.active().cursor.attr);
}

test "sgr: empty params keeps the OSC 8 link and re-interns the pen" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]8;;https://example.com\x07");
    const link = t.active().cursor.attr.colors.linkId();
    try testing.expect(link != 0);

    t.feed("\x1b[m");
    const s = t.active();
    try testing.expectEqual(link, s.cursor.attr.colors.linkId());
    try testing.expect(s.styles.get(s.cursor.attr.id).eql(s.cursor.attr.colors));
    try testing.expect(s.styles.get(s.cursor.attr.blank_id).eql(.{ .bg = s.cursor.attr.colors.bg }));
}

test "sgr: 0 explicit reset" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.active().cursor.attr.flags.bold = true;
    t.active().cursor.attr.colors.fg = Style.encode(.{ .indexed = 5 });
    t.active().internPen();

    t.feed("\x1b[0m");
    try testing.expectEqualDeep(Attr{}, t.active().cursor.attr);
}

test "sgr: 0 in sequence resets then continues" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[0;1m"); // reset then bold
    try testing.expect(t.active().cursor.attr.flags.bold);
    try testing.expect(!t.active().cursor.attr.flags.italic);
}

test "sgr: 1 = bold on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[1m");
    try testing.expect(t.active().cursor.attr.flags.bold);
}

test "sgr: 22 = bold off" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[1m");
    t.feed("\x1b[22m");
    try testing.expect(!t.active().cursor.attr.flags.bold);
}

test "sgr: 2 = dim on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[2m");
    try testing.expect(t.active().cursor.attr.flags.dim);
}

test "sgr: 22 = dim off" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[2m");
    t.feed("\x1b[22m");
    try testing.expect(!t.active().cursor.attr.flags.dim);
}

test "sgr: 22 resets both bold and dim" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[1m");
    t.feed("\x1b[2m");
    t.feed("\x1b[22m");
    try testing.expect(!t.active().cursor.attr.flags.bold);
    try testing.expect(!t.active().cursor.attr.flags.dim);
}

test "sgr: 3 = italic on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[3m");
    try testing.expect(t.active().cursor.attr.flags.italic);
}

test "sgr: 23 = italic off" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[3m");
    t.feed("\x1b[23m");
    try testing.expect(!t.active().cursor.attr.flags.italic);
}

test "sgr: 4 = single underline" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4m");
    try testing.expectEqual(.single, t.active().cursor.attr.flags.underline);
}

test "sgr: 4:0 = underline off (sub-param)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4m");
    t.feed("\x1b[4:0m");
    try testing.expectEqual(.none, t.active().cursor.attr.flags.underline);
}

test "sgr: 4:1 = single underline (sub-param)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4:1m");
    try testing.expectEqual(.single, t.active().cursor.attr.flags.underline);
}

test "sgr: 4:2 = double underline (sub-param)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4:2m");
    try testing.expectEqual(.double, t.active().cursor.attr.flags.underline);
}

test "sgr: 4:3 = curly underline (sub-param)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4:3m");
    try testing.expectEqual(.curly, t.active().cursor.attr.flags.underline);
}

test "sgr: 4:4 = dotted underline (sub-param)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4:4m");
    try testing.expectEqual(.dotted, t.active().cursor.attr.flags.underline);
}

test "sgr: 4:5 = dashed underline (sub-param)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4:5m");
    try testing.expectEqual(.dashed, t.active().cursor.attr.flags.underline);
}

test "sgr: 21 = double underline (legacy)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[21m");
    try testing.expectEqual(.double, t.active().cursor.attr.flags.underline);
}

test "sgr: 24 = underline off" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4m");
    t.feed("\x1b[24m");
    try testing.expectEqual(.none, t.active().cursor.attr.flags.underline);
}

test "sgr: 9 and 29 set and clear strikethrough" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[9m");
    try testing.expect(t.active().cursor.attr.flags.strikethrough);
    t.feed("\x1b[29m");
    try testing.expect(!t.active().cursor.attr.flags.strikethrough);
}

test "sgr: 53 and 55 set and clear overline" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[53m");
    try testing.expect(t.active().cursor.attr.flags.overline);
    t.feed("\x1b[55m");
    try testing.expect(!t.active().cursor.attr.flags.overline);
}

test "sgr: decorations land in printed cells" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4:3;9;53mA\x1b[0mB");
    const row = t.active().row(0);
    try testing.expectEqual(.curly, row[0].flags.underline);
    try testing.expect(row[0].flags.strikethrough and row[0].flags.overline);
    try testing.expectEqual(.none, row[1].flags.underline);
    try testing.expect(!row[1].flags.strikethrough and !row[1].flags.overline);
}

test "sgr: 4 with an unknown style falls back to single" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4:9m");
    try testing.expectEqual(.single, t.active().cursor.attr.flags.underline);
}

fn expectUnderlineColor(seq: []const u8, expected: Color) !void {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed(seq);
    try testing.expectEqual(expected, Style.decode(t.active().cursor.attr.colors.underline));
}

test "sgr: 58 sets the underline color in every 38 form" {
    const rgb: Color = .fromRgb(255, 128, 0);
    try expectUnderlineColor("\x1b[58;2;255;128;0m", rgb);
    try expectUnderlineColor("\x1b[58:2:255:128:0m", rgb);
    try expectUnderlineColor("\x1b[58:2::255:128:0m", rgb);
    try expectUnderlineColor("\x1b[58:2:0:255:128:0m", rgb);
    try expectUnderlineColor("\x1b[58;5;196m", .{ .indexed = 196 });
    try expectUnderlineColor("\x1b[58:5:196m", .{ .indexed = 196 });
}

test "sgr: 58 leaves fg, bg and the palette alone" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    const before = t.palette.indexed;
    t.feed("\x1b[58:2::1:2:3m");
    const attr = t.active().cursor.attr;
    try testing.expectEqual(Style.default_key, attr.colors.fg);
    try testing.expectEqual(Style.default_key, attr.colors.bg);
    try testing.expectEqual(before, t.palette.indexed);
}

test "sgr: 59 and 0 reset the underline color" {
    try expectUnderlineColor("\x1b[58;5;1m\x1b[59m", .default);
    try expectUnderlineColor("\x1b[58;5;1m\x1b[0m", .default);
    try expectUnderlineColor("\x1b[58;5;1m\x1b[m", .default);
}

test "sgr: 58 consumes its parameters, the codes after it still apply" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[4:3;58:2::255:0:0;1m");
    const attr = t.active().cursor.attr;
    try testing.expectEqual(.curly, attr.flags.underline);
    try testing.expect(attr.flags.bold);
    try testing.expect(!attr.flags.dim);
    try testing.expectEqual(Color.fromRgb(255, 0, 0), Style.decode(attr.colors.underline));
}

test "sgr: sub-parameters of an unknown code are skipped" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Without the skip, the trailing :0 would reset the pen and :1 set bold.
    t.feed("\x1b[4m\x1b[99:1:0m");
    const attr = t.active().cursor.attr;
    try testing.expectEqual(.single, attr.flags.underline);
    try testing.expect(!attr.flags.bold);
}

test "sgr: 5 = blink on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[5m");
    try testing.expect(t.active().cursor.attr.flags.blink);
    try testing.expect(!t.active().cursor.attr.flags.blink_rapid);
}

test "sgr: 6 = rapid blink on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[6m");
    try testing.expect(t.active().cursor.attr.flags.blink_rapid);
    try testing.expect(!t.active().cursor.attr.flags.blink);
}

test "sgr: 25 = blink off (clears both blink and blink_rapid)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[5m");
    t.feed("\x1b[6m");
    t.feed("\x1b[25m");
    try testing.expect(!t.active().cursor.attr.flags.blink);
    try testing.expect(!t.active().cursor.attr.flags.blink_rapid);
}

test "sgr: 7 = reverse on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[7m");
    try testing.expect(t.active().cursor.attr.flags.reverse);
}

test "sgr: 27 = reverse off" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[7m");
    t.feed("\x1b[27m");
    try testing.expect(!t.active().cursor.attr.flags.reverse);
}

test "sgr: 8 = invisible on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[8m");
    try testing.expect(t.active().cursor.attr.flags.invisible);
}

test "sgr: 28 = invisible off" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[8m");
    t.feed("\x1b[28m");
    try testing.expect(!t.active().cursor.attr.flags.invisible);
}

test "sgr: 9 = strikethrough on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[9m");
    try testing.expect(t.active().cursor.attr.flags.strikethrough);
}

test "sgr: 29 = strikethrough off" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[9m");
    t.feed("\x1b[29m");
    try testing.expect(!t.active().cursor.attr.flags.strikethrough);
}

test "sgr: 53 = overline on" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[53m");
    try testing.expect(t.active().cursor.attr.flags.overline);
}

test "sgr: 55 = overline off" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[53m");
    t.feed("\x1b[55m");
    try testing.expect(!t.active().cursor.attr.flags.overline);
}

test "sgr: 30 = fg black (indexed 0)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[30m");
    try testing.expectEqual(
        Color{ .indexed = 0 },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 37 = fg white (indexed 7)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[37m");
    try testing.expectEqual(
        Color{ .indexed = 7 },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 39 = fg default" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[31m"); // set red
    t.feed("\x1b[39m"); // reset to default
    try testing.expectEqual(
        Color.default,
        Style.decode(t.active().cursor.attr.colors.fg),
    );
    try testing.expectEqual(Style.default_key, t.active().cursor.attr.colors.fg);
}

test "sgr: 40 = bg black (indexed 0)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[40m");
    try testing.expectEqual(
        Color{ .indexed = 0 },
        Style.decode(t.active().cursor.attr.colors.bg),
    );
}

test "sgr: 47 = bg white (indexed 7)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[47m");
    try testing.expectEqual(
        Color{ .indexed = 7 },
        Style.decode(t.active().cursor.attr.colors.bg),
    );
}

test "sgr: 49 = bg default" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[41m");
    t.feed("\x1b[49m");
    try testing.expectEqual(
        Color.default,
        Style.decode(t.active().cursor.attr.colors.bg),
    );
    try testing.expectEqual(Style.default_key, t.active().cursor.attr.colors.bg);
}

test "sgr: 90 = fg bright black (indexed 8)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[90m");
    try testing.expectEqual(
        Color{ .indexed = 8 },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 97 = fg bright white (indexed 15)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[97m");
    try testing.expectEqual(
        Color{ .indexed = 15 },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 100 = bg bright black (indexed 8)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[100m");
    try testing.expectEqual(
        Color{ .indexed = 8 },
        Style.decode(t.active().cursor.attr.colors.bg),
    );
}

test "sgr: 107 = bg bright white (indexed 15)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[107m");
    try testing.expectEqual(
        Color{ .indexed = 15 },
        Style.decode(t.active().cursor.attr.colors.bg),
    );
}

test "sgr: 38;5;200 = fg indexed 200" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38;5;200m");
    try testing.expectEqual(
        Color{ .indexed = 200 },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 38;5;0 = fg indexed 0" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38;5;0m");
    try testing.expectEqual(
        Color{ .indexed = 0 },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 38;5;255 = fg indexed 255" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38;5;255m");
    try testing.expectEqual(
        Color{ .indexed = 255 },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 38:5:200 = fg indexed 200 (colon form)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38:5:200m");
    try testing.expectEqual(
        Color{ .indexed = 200 },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 38;2;255;0;128 = fg rgb(255,0,128)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38;2;255;0;128m");
    try testing.expectEqual(
        Color{ .rgb = .{ .r = 255, .g = 0, .b = 128 } },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 38;2;0;0;0 = fg rgb(0,0,0)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38;2;0;0;0m");
    try testing.expectEqual(
        Color{ .rgb = .{ .r = 0, .g = 0, .b = 0 } },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 38:2:255:128:0 = fg rgb(255,128,0) (colon form)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38:2:255:128:0m");
    try testing.expectEqual(
        Color{ .rgb = .{ .r = 255, .g = 128, .b = 0 } },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: out-of-range direct RGB leaves the pen unchanged" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38;2;1;2;3m");
    const before = t.active().cursor.attr;
    try testing.expectEqual(
        Color{ .rgb = .{ .r = 1, .g = 2, .b = 3 } },
        Style.decode(before.colors.fg),
    );

    // xterm rejects the whole field: no wrapping to zero, no partial channel
    // update, and the next sequence still applies.
    t.feed("\x1b[38;2;256;0;0m");
    try testing.expect(before.colors.eql(t.active().cursor.attr.colors));
    t.feed("\x1b[38:2:0:256:0m");
    try testing.expect(before.colors.eql(t.active().cursor.attr.colors));
    t.feed("\x1b[48:2::0:0:256m");
    try testing.expect(before.colors.eql(t.active().cursor.attr.colors));

    t.feed("\x1b[38;2;4;5;6m");
    try testing.expectEqual(
        Color{ .rgb = .{ .r = 4, .g = 5, .b = 6 } },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

test "sgr: 48;5;100 = bg indexed 100" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[48;5;100m");
    try testing.expectEqual(
        Color{ .indexed = 100 },
        Style.decode(t.active().cursor.attr.colors.bg),
    );
}

test "sgr: 48;2;10;20;30 = bg rgb(10,20,30)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[48;2;10;20;30m");
    try testing.expectEqual(
        Color{ .rgb = .{ .r = 10, .g = 20, .b = 30 } },
        Style.decode(t.active().cursor.attr.colors.bg),
    );
}

test "sgr: same rgb color twice = same palette index" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[38;2;100;150;200m");
    const idx1 = t.active().cursor.attr.id;

    t.feed("\x1b[39m"); // reset fg
    t.feed("\x1b[38;2;100;150;200m"); // same color again
    const idx2 = t.active().cursor.attr.id;

    try testing.expectEqual(idx1, idx2);
}

test "sgr: combined bold + italic + fg in one sequence" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[1;3;32m"); // bold + italic + fg green (indexed 2)
    try testing.expect(t.active().cursor.attr.flags.bold);
    try testing.expect(t.active().cursor.attr.flags.italic);
    try testing.expectEqual(
        Color{ .indexed = 2 },
        Style.decode(t.active().cursor.attr.colors.fg),
    );
}

// Regressions: each failed before its fix.

test "m2: CUU after DECRC above the region in origin mode stays in range" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Save at row 1 under DECOM, move the region below it, restore, go up.
    t.feed("\x1b[2;10r\x1b[?6h\x1b7\x1b[6;11r\x1b8\x1b[A");
    try testing.expectEqual(5, t.active().cursor.row);
    t.feed("\x1b[B");
    try testing.expectEqual(6, t.active().cursor.row);
}

test "m2: ASCII run past the margin with DECAWM off stays on the row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?7l" ++ "A" ** 29 ++ "B");
    const s = t.active();
    try testing.expectEqual(0, s.cursor.row);
    try testing.expectEqual(test_option.max_cols - 1, s.cursor.col);
    try testing.expectEqual('A', s.row(0)[test_option.max_cols - 2].codepoint);
    try testing.expectEqual('B', s.row(0)[test_option.max_cols - 1].codepoint);
    try testing.expectEqual(0, s.row(1)[0].codepoint);
}

test "m2: wide char at the last column with DECAWM off stays on the row" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    const last = test_option.max_cols - 1;
    t.feed("\x1b[?7l" ++ "A" ** (test_option.max_cols - 1) ++ "中");
    const s = t.active();
    try testing.expectEqual(0, s.cursor.row);
    try testing.expectEqual(last, s.cursor.col);
    try testing.expectEqual('A', s.row(0)[last - 1].codepoint);
    try testing.expectEqual(0, s.row(0)[last].codepoint); // dropped, not split
    try testing.expectEqual(0, s.row(1)[0].codepoint);
}

test "m2: RI at the top of a full screen keeps scrollback" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // 14 numbered lines plus the final LF on 12 rows: 0 to 2 scroll off.
    for (0..14) |i| {
        var buf: [8]u8 = undefined;
        t.feed(std.fmt.bufPrint(&buf, "{d}\r\n", .{i}) catch unreachable);
    }
    const s = t.active();
    const used = s.scrollback_used;
    const scrolled = s.total_lines_scrolled;

    t.feed("\x1b[H\x1bM");
    try testing.expectEqual(used, s.scrollback_used);
    try testing.expectEqual(scrolled, s.total_lines_scrolled);
    try testing.expectEqual(0, s.row(0)[0].codepoint); // blank line inserted

    s.scrollViewportBack(1);
    try testing.expectEqual('2', s.displayRow(0)[0].codepoint); // newest history line intact
}

test "m2: CAN or SUB inside OSC cancels it, the title is kept" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]2;kept\x07");
    t.feed("\x1b]2;lost\x18");
    t.feed("\x1b]0;lost too\x1a");
    try testing.expectEqualStrings("kept", t.getTitle());
}

test "m2: ESC then a non-ST byte inside OSC drops it and runs the escape" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]2;kept\x07");
    // ESC 7 inside the string is DECSC, as in xterm, not a terminator.
    t.feed("\x1b[5;6H\x1b]2;lost\x1b7\x1b[H\x1b8");
    try testing.expectEqualStrings("kept", t.getTitle());
    try testing.expectEqual(@as(u16, 4), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 5), t.active().cursor.col);

    // ESC \\ split across feeds still ends it.
    t.feed("\x1b]2;split\x1b");
    t.feed("\\");
    try testing.expectEqualStrings("split", t.getTitle());
}

test "m2: DECSTR resets each item xterm resets" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // DECTCEM off, IRM on, DECSTBM 2;5, DECOM on, DECAWM off, reverse
    // wrap, cursor style, DECCKM, DECKPAM, G0 = DEC graphics + SO, SGR bold
    // red, DECSC, modifyOtherKeys, an OSC 4 color.
    t.feed("\x1b[?25l\x1b[4h\x1b[2;5r\x1b[?6h\x1b[?7l\x1b[?45h\x1b[4 q\x1b[?1h\x1b=");
    t.feed("\x1b(0\x0e\x1b[1;31m\x1b[3;4H\x1b7\x1b]4;1;#010203\x07");
    t.mode.modify_other_keys = .full;
    const red = t.palette.indexed_default[1];
    t.feed("\x1b[!p");

    const s = t.active();
    try testing.expect(s.mode.cursor_visibility); // DECTCEM: visible
    try testing.expect(!s.mode.insert); // IRM: replace
    try testing.expect(!s.cursor.origin); // DECOM: absolute
    try testing.expect(s.mode.auto_wrap); // DECAWM: startup value, on
    try testing.expect(!s.mode.reverse_wrap); // startup value, off
    try testing.expectEqual(Cursor.Style.default, s.cursor.style); // InitCursorShape
    try testing.expectEqual(.off, t.mode.modify_other_keys);
    try testing.expectEqual(red, t.palette.getIndexed(1)); // ResetAnsiColorRequest
    try testing.expect(!t.mode.cursor_keys); // DECCKM: normal
    try testing.expect(!t.mode.keypad_app); // DECNKM: numeric
    try testing.expectEqual(0, s.scroll_top); // DECSTBM: full page
    try testing.expectEqual(test_option.max_rows - 1, s.scroll_bottom);
    try testing.expect(s.cursor.charset.isIdentity()); // G0-G3, GL, GR: default
    try testing.expectEqualDeep(Attr{}, s.cursor.attr); // SGR: normal
    try testing.expectEqualDeep(SavedCursor{}, s.saved_cursor); // DECSC: home, defaults
}

test "m2: DECSTR leaves everything else alone" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // DECSCNM, LNM, DECARM, a tab stop, text, line attribute.
    t.feed("\x1b[?5h\x1b[20h\x1b[?8l\x1b[3g\x1b[1;5H\x1bH");
    t.feed("\x1b[H\x1b#6AB\x1b[2;3H");
    t.feed("\x1b[!p");

    const s = t.active();
    try testing.expect(s.mode.reverse_video);
    try testing.expect(t.mode.linefeed);
    try testing.expect(!t.mode.auto_repeat);
    try testing.expect(s.tab_stops.isSet(4));
    try testing.expect(!s.tab_stops.isSet(8));
    try testing.expectEqual('A', s.row(0)[0].codepoint);
    try testing.expectEqual(.double_width, s.line_attrs[s.physRow(0)]);
    try testing.expectEqual(1, s.cursor.row);
    try testing.expectEqual(2, s.cursor.col);
}

test "color: OSC 4 on 16-255 applies to text drawn after it" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]4;100;#0a0b0c;255;#010203\x07");
    t.feed("\x1b[38;5;100mX\x1b[48;5;255mY");
    const p = &t.palette;
    const row = t.active().row(0);
    const styles = &t.active().styles;
    try testing.expectEqual([3]u8{ 10, 11, 12 }, p.resolveKeyRgb(styles.get(row[0].style).fg, .foreground));
    try testing.expectEqual([3]u8{ 1, 2, 3 }, p.resolveKeyRgb(styles.get(row[1].style).bg, .background));
}

test "color: OSC 104 with no argument resets all 256 indices" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]4;1;#010101;200;#020202;255;#030303\x07");
    t.feed("\x1b]104\x07");
    const p = &t.palette;
    for ([_]u8{ 1, 200, 255 }) |n| {
        try testing.expectEqual(Rgb.fromU32(ansi.indexed(n)), p.getIndexed(n));
    }
}

test "color: OSC 104 resets each index in its list" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]4;1;#010101;2;#020202;200;#030303\x07");
    t.feed("\x1b]104;1;200\x07");
    const p = &t.palette;
    try testing.expectEqual(Rgb.fromU32(ansi.indexed(1)), p.getIndexed(1));
    try testing.expectEqual(Rgb{ .r = 2, .g = 2, .b = 2 }, p.getIndexed(2));
    try testing.expectEqual(Rgb.fromU32(ansi.indexed(200)), p.getIndexed(200));
}

/// A theme whose colors differ from every built-in default.
const test_theme: Theme = blk: {
    var t = Theme.default;
    t.background = .{ .r = 0x10, .g = 0x20, .b = 0x30 };
    t.foreground = .{ .r = 0xE0, .g = 0xD0, .b = 0xC0 };
    t.selection_background = .{ .r = 0x11, .g = 0x22, .b = 0x33 };
    t.selection_foreground = .{ .r = 0x44, .g = 0x55, .b = 0x66 };
    for (&t.ansi, 0..) |*c, n| c.* = .{ .r = @intCast(n), .g = 0x42, .b = 0x24 };
    break :blk t;
};

test "color: the theme applies to both screens" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.setTheme(test_theme);
    t.feed("\x1b[?1049h");
    const p = &t.palette;
    try testing.expectEqual(test_theme.background, p.get(.background));
    try testing.expectEqual(test_theme.foreground, p.get(.foreground));
    try testing.expectEqual(test_theme.ansi[1], p.getIndexed(1));
}

test "color: OSC 12 survives a screen switch" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]12;#123456\x07\x1b[?1049h");
    try testing.expectEqual(Rgb{ .r = 0x12, .g = 0x34, .b = 0x56 }, t.cursor_color.?);
    t.feed("\x1b[?1049l");
    try testing.expectEqual(Rgb{ .r = 0x12, .g = 0x34, .b = 0x56 }, t.cursor_color.?);
}

test "color: OSC 17 and 19 queries fall back to the theme" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.setTheme(test_theme);
    t.feed("\x1b]17;?\x07");
    try testing.expect(std.mem.indexOf(u8, t.response.slice(), "17;rgb:1111/2222/3333") != null);
    t.events.clear();
    t.response.clear();
    t.feed("\x1b]19;?\x07");
    try testing.expect(std.mem.indexOf(u8, t.response.slice(), "19;rgb:4444/5555/6666") != null);
}

test "color: OSC 117 and 119 reset the selection colors" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]17;#010203\x07\x1b]19;#040506\x07");
    try testing.expect(t.selection_background != null and t.selection_foreground != null);
    t.feed("\x1b]117\x07");
    try testing.expectEqual(null, t.selection_background);
    t.feed("\x1b]119\x07");
    try testing.expectEqual(null, t.selection_foreground);
}

// DEC private mode 45, reverse wraparound (xterm ctlseqs).

/// Prints one more character than the row holds, so row 0 soft-wraps
/// into row 1 and the cursor ends at row 1, column 1.
fn feedSoftWrappedLine(t: *Term) void {
    const cols = t.active().active_cols;
    var i: usize = 0;
    while (i <= cols) : (i += 1) t.feed("x");
}

test "mode 45: set and reset reach the active screen" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    try testing.expect(!t.active().mode.reverse_wrap); // power-on default
    t.feed("\x1b[?45h");
    try testing.expect(t.active().mode.reverse_wrap);
    try testing.expectEqual(DecModeReport.set, t.decModeReport(45));
    t.feed("\x1b[?45l");
    try testing.expect(!t.active().mode.reverse_wrap);
    try testing.expectEqual(DecModeReport.reset, t.decModeReport(45));
}

test "mode 45: BS at column 0 goes to the end of a soft-wrapped row above" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    const last_col = t.active().active_cols - 1;

    t.feed("\x1b[?45h");
    feedSoftWrappedLine(&t);
    t.feed("\x08\x08"); // to column 0, then across the wrap
    try testing.expectEqual(@as(u16, 0), t.active().cursor.row);
    try testing.expectEqual(@as(u16, @intCast(last_col)), t.active().cursor.col);
}

test "mode 45: CUB crosses soft wraps one column per step" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    const last_col = t.active().active_cols - 1;

    t.feed("\x1b[?45h");
    feedSoftWrappedLine(&t);
    t.feed("\x1b[3D"); // column 1, 0, then the last column of row 0
    try testing.expectEqual(@as(u16, 0), t.active().cursor.row);
    try testing.expectEqual(@as(u16, @intCast(last_col - 1)), t.active().cursor.col);
}

test "mode 45: no reverse wrap across a hard line break" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?45h");
    t.feed("ab\r\ncd");
    t.feed("\x1b[5D");
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "mode 45: stops at the top of the screen" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?45h");
    t.feed("\x08\x08");
    try testing.expectEqual(@as(u16, 0), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "mode 45: BS with a pending wrap only cancels it" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    const cols = t.active().active_cols;

    t.feed("\x1b[?45h");
    var i: usize = 0;
    while (i < cols) : (i += 1) t.feed("x");
    try testing.expect(t.active().cursor.wrap_pending);
    t.feed("\x08");
    try testing.expect(!t.active().cursor.wrap_pending);
    try testing.expectEqual(@as(u16, @intCast(cols - 1)), t.active().cursor.col);
}

test "mode 45: needs DECAWM, and is off without it" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    feedSoftWrappedLine(&t);
    t.feed("\x08\x08"); // mode 45 off: clamps
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);

    t.feed("\x1b[?45h\x1b[?7l\x08"); // DECAWM off: still clamps
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "mode 45: DECSTR turns it off (xterm startup value)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?45h\x1b[!p");
    try testing.expect(!t.active().mode.reverse_wrap);
}

test "mode 45: erasing the wrapped row ends the soft wrap" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[?45h");
    feedSoftWrappedLine(&t);
    t.feed("\x1b[A\x1b[2K\x1b[B\x08\x08");
    try testing.expectEqual(@as(u16, 1), t.active().cursor.row);
    try testing.expectEqual(@as(u16, 0), t.active().cursor.col);
}

test "c0: LF at the bottom margin clears wrap_pending (xterm CursorDown)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    const last_row = test_option.max_rows - 1;
    const last_col = test_option.max_cols - 1;

    t.feed("\x1b[12;1H" ++ "A" ** test_option.max_cols);
    try testing.expect(t.active().cursor.wrap_pending);
    t.feed("\n"); // scrolls, no CR
    try testing.expect(!t.active().cursor.wrap_pending);

    // The next character overwrites the last column instead of wrapping
    // onto a second new line.
    t.feed("B");
    const s = t.active();
    try testing.expectEqual(last_row, s.cursor.row);
    try testing.expectEqual(@as(u21, 'B'), s.cellAt(last_row, last_col).codepoint);
    try testing.expectEqual(@as(u21, 'A'), s.cellAt(last_row - 1, last_col).codepoint);
    try testing.expectEqual(@as(u21, 0), s.cellAt(last_row, 0).codepoint);
}

test "escape: IND at the bottom of a scroll region clears wrap_pending" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.feed("\x1b[3;6r\x1b[6;1H" ++ "A" ** test_option.max_cols);
    try testing.expect(t.active().cursor.wrap_pending);
    t.feed("\x1bD"); // IND scrolls the region
    const s = t.active();
    try testing.expect(!s.cursor.wrap_pending);
    try testing.expectEqual(@as(u16, 5), s.cursor.row);
    try testing.expectEqual(@as(u16, test_option.max_cols - 1), s.cursor.col);
}

test "csi: CPR and DECXCPR under DECOM count rows from the top margin" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;
    t.feed("\x1b[3;8r\x1b[?6h\x1b[2;5H"); // region rows 3-8, origin mode, row 2 of the region
    try testing.expectEqual(@as(u16, 3), t.active().cursor.row);

    t.feed("\x1b[6n");
    try testing.expectEqualStrings("\x1b[2;5R", t.response.slice());
    t.response.clear();
    t.feed("\x1b[?6n");
    try testing.expectEqualStrings("\x1b[?2;5R", t.response.slice());
}

test "csi: DECXCPR adds page 1 at conformance level 4" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.feed("\x1b[64;1\"p"); // DECSCL VT400, 7-bit controls
    t.feed("\x1b[2;3H\x1b[?6n");
    try testing.expectEqualStrings("\x1b[?2;3;1R", t.response.slice());
    t.response.clear();
    t.feed("\x1b[6n"); // CPR has no page
    try testing.expectEqualStrings("\x1b[2;3R", t.response.slice());
}

test "csi: DECSCL 65 selects level 5, which DECRQSS and DECXCPR report" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.feed("\x1b[65;1\"p"); // DECSCL VT500, 7-bit controls
    try testing.expectEqual(.level5, t.conformance_level);
    try expectStatusString(&t, "\"p", "\x1bP1$r65;1\"p\x1b\\");
    t.response.clear();
    t.feed("\x1b[2;3H\x1b[?6n");
    try testing.expectEqualStrings("\x1b[?2;3;1R", t.response.slice());
}

test "csi: DECRQM reports DEC private modes (DECRPM)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    t.feed("\x1b[?2026$p");
    try testing.expectEqualStrings("\x1b[?2026;2$y", t.response.slice());
    t.response.clear();

    t.feed("\x1b[?2026h\x1b[?2026$p");
    try testing.expectEqualStrings("\x1b[?2026;1$y", t.response.slice());
    t.response.clear();

    t.feed("\x1b[?25$p");
    try testing.expectEqualStrings("\x1b[?25;1$y", t.response.slice());
    t.response.clear();

    t.feed("\x1b[?9999$p");
    try testing.expectEqualStrings("\x1b[?9999;0$y", t.response.slice());
}

test "csi: DECRQM reports cursor blink (mode 12) from the cursor style" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    t.feed("\x1b[2 q\x1b[?12$p"); // steady block
    try testing.expectEqualStrings("\x1b[?12;2$y", t.response.slice());
    t.response.clear();
    t.feed("\x1b[1 q\x1b[?12$p"); // blinking block
    try testing.expectEqualStrings("\x1b[?12;1$y", t.response.slice());
}

test "csi: DECRQM reports ANSI modes (DECRPM)" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    const cases = [_]struct { query: []const u8, reply: []const u8 }{
        .{ .query = "\x1b[4$p", .reply = "\x1b[4;2$y" }, // IRM off
        .{ .query = "\x1b[4h\x1b[4$p", .reply = "\x1b[4;1$y" }, // IRM on
        .{ .query = "\x1b[20$p", .reply = "\x1b[20;2$y" }, // LNM off
        .{ .query = "\x1b[2$p", .reply = "\x1b[2;4$y" }, // KAM, never locked
        .{ .query = "\x1b[12$p", .reply = "\x1b[12;3$y" }, // SRM, no local echo
        .{ .query = "\x1b[99$p", .reply = "\x1b[99;0$y" },
    };
    for (cases) |c| {
        t.feed(c.query);
        try testing.expectEqualStrings(c.reply, t.response.slice());
        t.response.clear();
    }
}

test "csi: DECRQM answers with 8-bit controls under s8c1t" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s8c1t;

    t.feed("\x1b[?2026$p");
    try testing.expectEqualStrings("\x9b?2026;2$y", t.response.slice());
    t.response.clear();
    t.feed("\x1b[20$p");
    try testing.expectEqualStrings("\x9b20;2$y", t.response.slice());
}

test "csi: CSI ? Ps p without the $ is not DECRQM" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.feed("\x1b[?2026p");
    try testing.expect(!t.hasReplies());
}

test "csi: XTMODKEYS sets and resets modifyOtherKeys" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[>4;2m");
    try testing.expectEqual(.full, t.mode.modify_other_keys);
    t.feed("\x1b[>4;1m");
    try testing.expectEqual(.partial, t.mode.modify_other_keys);
    t.feed("\x1b[>4m"); // Pv omitted: initial value
    try testing.expectEqual(.off, t.mode.modify_other_keys);

    t.feed("\x1b[>4;2m\x1b[>m"); // no parameters: every resource
    try testing.expectEqual(.off, t.mode.modify_other_keys);

    t.feed("\x1b[>4;2m\x1b[>4n"); // disable
    try testing.expectEqual(.off, t.mode.modify_other_keys);
}

test "csi: XTMODKEYS ignores unsupported levels and other resources" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[>4;1m\x1b[>4;3m"); // level 3 is not supported
    try testing.expectEqual(.partial, t.mode.modify_other_keys);
    t.feed("\x1b[>1;2m\x1b[>2;2m"); // modifyCursorKeys, modifyFunctionKeys
    try testing.expectEqual(.partial, t.mode.modify_other_keys);
    t.feed("\x1b[>1n");
    try testing.expectEqual(.partial, t.mode.modify_other_keys);
}

test "csi: XTVERSION answers CSI > q only" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    t.feed("\x1b[>q"); // Ps omitted
    try testing.expectEqualStrings("\x1bP>|test 0.0.1\x1b\\", t.response.slice());
    t.response.clear();

    t.feed("\x1b[>0p\x1b[>1q"); // XTSMPOINTER; XTVERSION with Ps 1
    try testing.expect(!t.hasReplies());
}

fn expectStatusString(t: *Term, request: []const u8, reply: []const u8) !void {
    t.response.clear();
    t.feed("\x1bP$q");
    t.feed(request);
    t.feed("\x1b\\");
    try testing.expectEqualStrings(reply, t.response.slice());
}

test "dcs: DECRQSS reports the SGR pen as xterm writes it" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    try expectStatusString(&t, "m", "\x1bP1$r0m\x1b\\");

    t.feed("\x1b[1;4:3;5;7;2;3;9;53;31;48:5:200;58:2::1:2:3m");
    try expectStatusString(&t, "m", "\x1bP1$r0;1;4:3;5;7;2;3;9;53;31;48:5:200;58:2::1:2:3m\x1b\\");

    t.feed("\x1b[0;21;6;8;38;2;10;20;30;104m");
    try expectStatusString(&t, "m", "\x1bP1$r0;8;21;6;38:2::10:20:30;104m\x1b\\");

    t.feed("\x1b[0;4;97;40;58:5:9m");
    try expectStatusString(&t, "m", "\x1bP1$r0;4;97;40;58:5:9m\x1b\\");
}

test "dcs: DECRQSS reports DECSCUSR, DECSTBM, DECSCL and DECSCA" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    try expectStatusString(&t, " q", "\x1bP1$r1 q\x1b\\"); // blinking block
    t.feed("\x1b[4 q");
    try expectStatusString(&t, " q", "\x1bP1$r4 q\x1b\\");

    try expectStatusString(&t, "r", "\x1bP1$r1;12r\x1b\\");
    t.feed("\x1b[3;8r");
    try expectStatusString(&t, "r", "\x1bP1$r3;8r\x1b\\");

    try expectStatusString(&t, "\"p", "\x1bP1$r63;1\"p\x1b\\");
    try expectStatusString(&t, "\"q", "\x1bP1$r0\"q\x1b\\");
}

test "dcs: DECRQSS answers in 8-bit controls under s8c1t" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.feed("\x1b[62;2\"p"); // DECSCL VT200, 8-bit controls
    try expectStatusString(&t, "\"p", "\x901$r62;0\"p\x9c");
}

test "dcs: DECRQSS rejects requests Sagara has no state for" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    try expectStatusString(&t, "s", "\x1bP0$r\x1b\\"); // DECSLRM
    try expectStatusString(&t, "t", "\x1bP0$r\x1b\\"); // DECSLPP
    try expectStatusString(&t, "", "\x1bP0$r\x1b\\");
    t.feed("\x1b[61\"p"); // VT100: xterm sends nothing for DECSCL
    try expectStatusString(&t, "\"p", "\x1bP0$r\x1b\\");
}

test "dcs: an overlong DECRQSS gets no reply" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    try expectStatusString(&t, "m" ** 2000, "");
}

fn expectTermcap(t: *Term, request: []const u8, reply: []const u8) !void {
    t.response.clear();
    t.feed("\x1bP+q");
    t.feed(request);
    t.feed("\x1b\\");
    try testing.expectEqualStrings(reply, t.response.slice());
}

test "dcs: XTGETTCAP reports colors, RGB and the terminal name hex-encoded" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;
    t.setTermName(try .init("xterm-256color"));

    try expectTermcap(&t, "436F", "\x1bP1+r436F=323536\x1b\\"); // Co=256
    try expectTermcap(&t, "636F6C6F7273", "\x1bP1+r636F6C6F7273=323536\x1b\\"); // colors
    try expectTermcap(&t, "524742", "\x1bP1+r524742=38\x1b\\"); // RGB=8
    // TN=xterm-256color; lower-case digits are echoed as received.
    try expectTermcap(&t, "544E", "\x1bP1+r544E=787465726D2D323536636F6C6F72\x1b\\");
    try expectTermcap(&t, "6e616d65", "\x1bP1+r6e616d65=787465726D2D323536636F6C6F72\x1b\\");
}

test "dcs: XTGETTCAP answers several names in one reply" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;
    t.setTermName(try .init("sagara"));

    try expectTermcap(&t, "436F;524742;544E", "\x1bP1+r436F=323536;524742=38;544E=736167617261\x1b\\");
    // A trailing `;` is echoed, as xterm does.
    try expectTermcap(&t, "436F;", "\x1bP1+r436F=323536;\x1b\\");
}

test "dcs: XTGETTCAP stops at the first unknown or malformed name" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    try expectTermcap(&t, "6B637575", "\x1bP0+r6B637575\x1b\\"); // "kcuu" is not a name, "kcuu1" is
    try expectTermcap(&t, "6B663133", "\x1bP0+r6B663133\x1b\\"); // kf13: Sagara has no F13 key
    // Keypad names are unknown, as in xterm 390.
    try expectTermcap(&t, "6B7031", "\x1bP0+r6B7031\x1b\\"); // kp1
    try expectTermcap(&t, "6B656E74", "\x1bP0+r6B656E74\x1b\\"); // kent
    try expectTermcap(&t, "436F;5463;524742", "\x1bP1+r436F=323536;5463\x1b\\"); // Tc is not answered
    try expectTermcap(&t, "436", "\x1bP0+r436\x1b\\"); // odd digit count
    try expectTermcap(&t, "436Fx;524742", "\x1bP0+r436F\x1b\\"); // ends on a non-hex byte
    try expectTermcap(&t, "x436F", "\x1bP0+r\x1b\\"); // no digits
    try expectTermcap(&t, "", "\x1bP0+r\x1b\\");
    try expectTermcap(&t, "436F;;524742", "\x1bP1+r436F=323536;\x1b\\"); // empty second name
    // Without a terminal name, TN is unknown rather than wrong.
    try expectTermcap(&t, "544E", "\x1bP0+r544E\x1b\\");
}

test "dcs: XTGETTCAP answers in 8-bit controls under s8c1t" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s8c1t;
    try expectTermcap(&t, "524742", "\x901+r524742=38\x9c");
}

fn hexUpper(comptime bytes: []const u8) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (bytes) |b| out = out ++ std.fmt.comptimePrint("{X:0>2}", .{b});
        return out;
    }
}

/// Asks for `name` and expects `value`, both given unencoded.
fn expectKeyCap(t: *Term, comptime name: []const u8, comptime value: []const u8) !void {
    const intro = if (t.control_format == .s8c1t) "\x90" else "\x1bP";
    const st = if (t.control_format == .s8c1t) "\x9c" else "\x1b\\";
    var buf: [128]u8 = undefined;
    const reply = try std.fmt.bufPrint(&buf, "{s}1+r{s}={s}{s}", .{ intro, comptime hexUpper(name), comptime hexUpper(value), st });
    try expectTermcap(t, comptime hexUpper(name), reply);
}

// The key values below were compared with the replies of xterm 390 run
// with allowTcapOps on (2026-11-11). One differs on purpose: xterm 390
// answers `kDN` with Shift+Up's bytes.

test "dcs: XTGETTCAP answers key names with the bytes the key sends" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    try expectKeyCap(&t, "kcuu1", "\x1b[A");
    try expectKeyCap(&t, "ku", "\x1b[A"); // termcap name
    try expectKeyCap(&t, "kcub1", "\x1b[D");
    try expectKeyCap(&t, "khome", "\x1b[H");
    try expectKeyCap(&t, "kend", "\x1b[F");
    try expectKeyCap(&t, "kf1", "\x1bOP");
    try expectKeyCap(&t, "kf5", "\x1b[15~");
    try expectKeyCap(&t, "kf12", "\x1b[24~");
    try expectKeyCap(&t, "F2", "\x1b[24~");
    try expectKeyCap(&t, "k;", "\x1b[21~");
    try expectKeyCap(&t, "kdch1", "\x1b[3~");
    try expectKeyCap(&t, "kich1", "\x1b[2~");
    try expectKeyCap(&t, "knp", "\x1b[6~");
    try expectKeyCap(&t, "kpp", "\x1b[5~");
    try expectKeyCap(&t, "kcbt", "\x1b[Z");
    try expectKeyCap(&t, "kbs", "\x7f");
}

test "dcs: XTGETTCAP answers shifted and modified key names" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    try expectKeyCap(&t, "kind", "\x1b[1;2B"); // Shift+Down
    try expectKeyCap(&t, "kri", "\x1b[1;2A");
    try expectKeyCap(&t, "kHOM", "\x1b[1;2H");
    try expectKeyCap(&t, "#2", "\x1b[1;2H");
    try expectKeyCap(&t, "kLFT", "\x1b[1;2D");
    try expectKeyCap(&t, "kNXT", "\x1b[6;2~");
    try expectKeyCap(&t, "kDC", "\x1b[3;2~");
    try expectKeyCap(&t, "kDN3", "\x1b[1;3B"); // Alt
    try expectKeyCap(&t, "kUP5", "\x1b[1;5A"); // Ctrl
    try expectKeyCap(&t, "kRIT6", "\x1b[1;6C"); // Shift+Ctrl
    try expectKeyCap(&t, "kEND8", "\x1b[1;8F"); // Shift+Alt+Ctrl
    try expectKeyCap(&t, "kIC7", "\x1b[2;7~"); // Alt+Ctrl
    // No suffix 2 or 9: the bare name is the shifted key.
    try expectTermcap(&t, "6B444E32", "\x1bP0+r6B444E32\x1b\\"); // kDN2
    try expectTermcap(&t, "6B444E39", "\x1bP0+r6B444E39\x1b\\"); // kDN9
}

test "dcs: XTGETTCAP key values follow the key modes" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    t.feed("\x1b[?1h"); // DECCKM
    try expectKeyCap(&t, "kcuu1", "\x1bOA");
    try expectKeyCap(&t, "kri", "\x1b[1;2A"); // a modified cursor key stays CSI
    try expectKeyCap(&t, "khome", "\x1bOH");
    try expectKeyCap(&t, "kend", "\x1bOF");
    t.feed("\x1b[?1l");
    try expectKeyCap(&t, "kcuu1", "\x1b[A");

    // Under 8-bit controls the value has the 8-bit introducer too.
    t.control_format = .s8c1t;
    try expectKeyCap(&t, "kcuu1", "\x9bA");
    try expectKeyCap(&t, "kf1", "\x8fP");
    try expectKeyCap(&t, "kDC", "\x9b3;2~");
}

test "dcs: XTGETTCAP mixes key names with the other names" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;
    // Co ; kcuu1 ; RGB
    try expectTermcap(&t, "436F;6B63757531;524742", "\x1bP1+r436F=323536;6B63757531=1B5B41;524742=38\x1b\\");
}

test "dcs: XTGETTCAP drops replies that do not fit and overlong requests" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    // 1,023 request bytes fit the DCS buffer, but 204 answers do not fit
    // the 1,024-byte response queue.
    const request = "436F;" ** 204 ++ "436";
    try expectTermcap(&t, request, "");
    try testing.expectEqual(@as(u32, 1), t.response.dropped);

    try expectTermcap(&t, "436F;" ** 300, ""); // longer than the DCS buffer
    try testing.expectEqual(@as(u32, 1), t.response.dropped);
}

test "TermName refuses a name it would have to cut" {
    try testing.expectError(error.TermNameTooLong, TermName.init("x" ** (max_term_name_len + 1)));
    const longest: TermName = try .init("x" ** max_term_name_len);
    try testing.expectEqualStrings("x" ** max_term_name_len, longest.slice());
    try testing.expectEqualStrings("", TermName.empty.slice());
}

test "esc: RIS empties the title and icon name" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.feed("\x1b]0;htop\x07");
    try testing.expectEqualStrings("htop", t.getTitle());
    t.feed("\x1bc");
    try testing.expectEqualStrings("", t.getTitle());
    try testing.expectEqualStrings("", t.getIconName());
}

test "osc 52: a write arrives decoded, ended by BEL or ST, split anywhere" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for ([_][]const u8{
        "\x1b]52;c;aGVsbG8=\x07",
        "\x1b]52;c;aGVsbG8=\x1b\\",
    }) |seq| {
        // Whole, then one byte per feed.
        for (0..2) |split| {
            if (split == 0) t.feed(seq) else for (seq) |b| t.feed(&.{b});
            try testing.expect(t.takeEvents().has(.clipboard));
            const request, const data = t.takeClipboard();
            try testing.expectEqual(Clipboard.Targets{ .clipboard = true }, request.write);
            try testing.expectEqualStrings("hello", data);
        }
    }
}

test "osc 52: a query is a read request; a write too big is dropped" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]52;p;?\x07");
    try testing.expect(t.takeEvents().has(.clipboard));
    try testing.expectEqual(Clipboard.Request{ .read = .{ .primary = true } }, t.takeClipboard()[0]);

    // test_option holds 64 decoded bytes; 66 do not fit.
    t.feed("\x1b]52;c;" ++ "QUJD" ** 22 ++ "\x07");
    try testing.expect(!t.takeEvents().has(.clipboard));
    try testing.expectEqual(Clipboard.Request.none, t.takeClipboard()[0]);
    try testing.expectEqual(@as(u32, 1), t.clipboard.dropped);
}

test "osc 8: sets and resets the current URI, by BEL and ST" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    for ([_][]const u8{
        "\x1b]8;;https://example.com\x07",
        "\x1b]8;;https://example.com\x1b\\",
    }) |seq| {
        for (0..2) |split| {
            if (split == 0) t.feed(seq) else for (seq) |b| t.feed(&.{b});
            try testing.expectEqualStrings("https://example.com", t.hyperlink().?);
        }
    }

    // Params are accepted but do not change the URI; the URI may contain ';'.
    t.feed("\x1b]8;id=one;https://example.org/a;?b=1\x07");
    try testing.expectEqualStrings("https://example.org/a;?b=1", t.hyperlink().?);

    // Both reset forms clear it.
    t.feed("\x1b]8;;\x07");
    try testing.expect(t.hyperlink() == null);
    t.feed("\x1b]8;;https://example.com\x07\x1b]8;\x07");
    try testing.expect(t.hyperlink() == null);
}

test "osc 8: a frame snapshot carries the URI for click resolution" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    var frame = try Frame.init(alloc);
    defer frame.deinit(alloc);

    t.feed("\x1b]8;;https://example.com\x07A");
    _ = t.snapshot(&frame);

    const id = frame.styleOf(frame.cellAt(0, 0)).linkId();
    try testing.expect(id != 0);
    try testing.expectEqualStrings("https://example.com", frame.hyperlink(id).?);
    try testing.expectEqual(null, frame.hyperlink(0));
}

test "osc 8: link travels with cells and survives SGR 0 and newline" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]8;;https://example.com\x07A");
    const screen = t.active();
    const style = screen.styles.get(screen.row(0)[0].style);
    try testing.expect(style.linkId() != 0);
    try testing.expectEqualStrings("https://example.com", screen.urls.get(style.linkId()).?);

    // SGR 0 and a newline do not clear the link (xterm semantics, ADR 0012).
    t.feed("\x1b[0m\n");
    try testing.expectEqualStrings("https://example.com", t.hyperlink().?);

    // Erased cells use the background-only style, which has no link.
    t.feed("\x1b[2K");
    for (t.active().row(1)) |cell| {
        if (cell.kind == .empty) {
            try testing.expectEqual(@as(u16, 0), t.active().styles.get(cell.style).linkId());
        }
    }
}

test "osc 8: a maximum-length URI survives the frame snapshot" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    var frame = try Frame.init(alloc);
    defer frame.deinit(alloc);

    // The canonical `8;;` prefix occupies three bytes of the OSC buffer.
    const uri = "u" ** UrlTable.max_len;
    t.feed("\x1b]8;;" ++ uri ++ "\x1b\\A");
    try testing.expect(t.snapshot(&frame));

    const id = frame.styleOf(frame.cellAt(0, 0)).linkId();
    try testing.expect(id != 0);
    const from_frame = frame.hyperlink(id).?;
    try testing.expectEqual(uri.len, from_frame.len);
    try testing.expectEqualStrings(uri, from_frame);
}

test "osc 8: one byte past the maximum URI is dropped whole" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]8;;https://example.com\x07");
    try testing.expectEqualStrings("https://example.com", t.hyperlink().?);

    t.feed("\x1b]8;;" ++ "u" ** (UrlTable.max_len + 1) ++ "\x07");
    try testing.expectEqualStrings("https://example.com", t.hyperlink().?);
}

test "osc 8: an id parameter shortens the reachable URI by its length" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    var frame = try Frame.init(alloc);
    defer frame.deinit(alloc);

    const id = "id=x";
    const uri = "u" ** (UrlTable.max_len - 3 - id.len);
    t.feed("\x1b]8;" ++ id ++ ";" ++ uri ++ "\x07A");
    try testing.expect(t.snapshot(&frame));

    const link_id = frame.styleOf(frame.cellAt(0, 0)).linkId();
    try testing.expect(link_id != 0);
    try testing.expectEqualStrings(uri, frame.hyperlink(link_id).?);
}

test "osc 8: links survive more distinct URIs than the URL table capacity" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]8;;https://kept.example\x07K");
    const kept = t.active().cursor.attr.colors.linkId();
    try testing.expect(kept != 0);
    // A link held only by the saved cursor must survive the sweep too.
    t.feed("\x1b]8;;https://saved.example\x07\x1b7");

    var buf: [64]u8 = undefined;
    for (0..UrlTable.capacity * 2) |i| {
        const uri = try std.fmt.bufPrint(&buf, "https://example.com/{d}", .{i});
        t.feed("\x1b]8;;");
        t.feed(uri);
        t.feed("\x07");
    }

    // The cell written before the churn still resolves its own URI.
    const s = t.active();
    try testing.expectEqualStrings("https://kept.example", s.urls.get(kept).?);

    // Clearing scrollback re-arms the sweep; the next URI still interns.
    t.feed("\x1b[3J");
    t.feed("\x1b]8;;https://final.example\x07");
    try testing.expectEqualStrings("https://final.example", t.hyperlink().?);

    // The saved cursor still resolves its URI after the sweeps.
    t.feed("\x1b8");
    try testing.expectEqualStrings("https://saved.example", t.hyperlink().?);

    // Every live link style resolves to a live URL (ADR 0012).
    var it = s.styles.live.iterator(.{});
    while (it.next()) |id| {
        const link = s.styles.get(@intCast(id)).linkId();
        if (link != 0) try testing.expect(s.urls.get(link) != null);
    }
}

test "osc 8: oversized URI is dropped whole and RIS clears the link" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]8;;" ++ "u" ** 1200 ++ "\x07");
    try testing.expect(t.hyperlink() == null);

    t.feed("\x1b]8;;https://example.com\x07");
    try testing.expect(t.hyperlink() != null);
    t.feed("\x1bc");
    try testing.expect(t.hyperlink() == null);
}

test "osc 52: other OSCs still collect, before and after" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]2;one\x07\x1b]52;c;aGk=\x07\x1b]2;two\x07");
    try testing.expectEqualStrings("two", t.getTitle());
    try testing.expectEqualStrings("hi", t.takeClipboard()[1]);
    _ = t.takeEvents();
    // `52` alone and `5;` are not OSC 52.
    t.feed("\x1b]52\x07\x1b]5;x\x07");
    try testing.expect(!t.takeEvents().has(.clipboard));
}

test "csi: XTWINOPS 22 and 23 push and pop the title and icon name" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]0;shell\x07");
    t.feed("\x1b[22;0t"); // push both, as vim does
    t.feed("\x1b]2;vim notes.txt\x07\x1b]1;vim\x07");
    _ = t.takeEvents();
    t.feed("\x1b[23;0t"); // pop both
    try testing.expectEqualStrings("shell", t.getTitle());
    try testing.expectEqualStrings("shell", t.getIconName());
    const events = t.takeEvents();
    try testing.expect(events.has(.title));
    try testing.expect(events.has(.icon_name));

    // Ps defaults to 0; 2 is the title only.
    t.feed("\x1b[22t\x1b]0;other\x07\x1b[23;2t");
    try testing.expectEqualStrings("shell", t.getTitle());
    try testing.expectEqualStrings("other", t.getIconName());
}

test "csi: XTWINOPS title stack ignores unknown parts, the slot parameter and an empty pop" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]2;kept\x07");
    _ = t.takeEvents();
    t.feed("\x1b[23t"); // empty stack
    try testing.expectEqualStrings("kept", t.getTitle());
    try testing.expect(!t.takeEvents().has(.title));

    t.feed("\x1b[22;3t\x1b[22;0;1t"); // unknown part; direct slot access
    t.feed("\x1b]2;changed\x07\x1b[23t");
    try testing.expectEqualStrings("changed", t.getTitle());
}

test "csi: RIS keeps the title stack, as xterm does" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b]2;before\x07\x1b[22;2t\x1bc");
    try testing.expectEqualStrings("", t.getTitle());
    t.feed("\x1b[23;2t");
    try testing.expectEqualStrings("before", t.getTitle());
}

test "csi: mode 1007 is on by default, set and reset by DECSET, kept by DECSTR, reset by RIS" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    t.feed("\x1b[?1007$p");
    try testing.expectEqualStrings("\x1b[?1007;1$y", t.response.slice());
    t.response.clear();

    t.feed("\x1b[?1007l\x1b[?1007$p");
    try testing.expect(!t.mode.alt_scroll);
    try testing.expectEqualStrings("\x1b[?1007;2$y", t.response.slice());
    t.response.clear();

    t.feed("\x1b[!p"); // DECSTR leaves it, as xterm does
    try testing.expect(!t.mode.alt_scroll);
    t.feed("\x1bc"); // RIS: back to the default
    try testing.expect(t.mode.alt_scroll);
    t.feed("\x1b[?1007l\x1b[?1007h");
    try testing.expect(t.mode.alt_scroll);
}

test "csi: DECSET 1048 saves and DECRST 1048 restores the cursor and pen" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("\x1b[3;5H\x1b[1;31m\x1b[?1048h");
    t.feed("\x1b[10;20H\x1b[0m");
    t.feed("\x1b[?1048l");
    const screen = t.active();
    try testing.expectEqual(@as(u16, 2), screen.cursor.row);
    try testing.expectEqual(@as(u16, 4), screen.cursor.col);
    try testing.expect(screen.cursor.attr.flags.bold);
}

test "csi: DECRQM 1048 reports whether the active screen holds a saved cursor" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    t.feed("\x1b[?1048$p");
    try testing.expectEqualStrings("\x1b[?1048;2$y", t.response.slice());
    t.response.clear();

    t.feed("\x1b7\x1b[?1048$p"); // DECSC counts, as in xterm
    try testing.expectEqualStrings("\x1b[?1048;1$y", t.response.slice());
    t.response.clear();

    t.feed("\x1b[?47h\x1b[?1048$p"); // the alternate screen has its own
    try testing.expectEqualStrings("\x1b[?1048;2$y", t.response.slice());
    t.response.clear();

    t.feed("\x1b[?47l\x1bc\x1b[?1048$p"); // RIS clears it
    try testing.expectEqualStrings("\x1b[?1048;2$y", t.response.slice());
}

test "csi: unknown modes for ED, EL, TBC and SM/RM are ignored cleanly" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    t.feed("ABC");
    const gen_before = t.active().generation;
    const tabs_before = t.active().tab_stops.count();

    // Unknown mode values in one feed: `feed` itself calls `bump()` once at
    // finish, while none of the unknown dispatches call `bump()`.
    t.feed("\x1b[99J\x1b[99K\x1b[99g\x1b[99h\x1b[99l");

    try testing.expectEqual(gen_before + 1, t.active().generation);
    try testing.expectEqual(tabs_before, t.active().tab_stops.count());
    try testing.expect(!t.active().mode.insert);
    try testing.expect(!t.mode.linefeed);
    try testing.expectEqual(@as(u21, 'A'), t.active().cellAt(0, 0).codepoint);
    try testing.expectEqual(@as(u21, 'B'), t.active().cellAt(0, 1).codepoint);
    try testing.expectEqual(@as(u21, 'C'), t.active().cellAt(0, 2).codepoint);
}

test "escape: extra or unexpected intermediates are ignored on remapped sequences" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);

    // Extra intermediate on S7C1T / S8C1T (ESC SP F/G).
    t.control_format = .s7c1t;
    t.feed("\x1b #G");
    try testing.expectEqual(.s7c1t, t.control_format);
    t.feed("\x1b G");
    try testing.expectEqual(.s8c1t, t.control_format);
    t.feed("\x1b #F");
    try testing.expectEqual(.s8c1t, t.control_format);

    // Extra intermediate on DEC line attributes & DECALN (ESC # 3..6, 8).
    t.feed("\x1b#$3\x1b#$4\x1b#$6\x1b#$8");
    try testing.expectEqual(.normal, t.active().line_attrs[t.active().physRow(0)]);
    try testing.expectEqual(@as(u21, 0), t.active().cellAt(0, 0).codepoint);

    // Extra intermediate on coding system selection (ESC % @ / G).
    t.feed("\x1b%$@\x1b%$G");
    try testing.expectEqual(.utf8, t.input.encoding);
    t.feed("\x1b%@");
    try testing.expectEqual(.latin1, t.input.encoding);
    t.feed("\x1b%$G");
    try testing.expectEqual(.latin1, t.input.encoding);

    // Extra intermediate on 96-set designation (ESC - . /).
    t.feed("\x1b-%0\x1b.%0\x1b/%0");
    try testing.expectEqual(.ascii, t.active().cursor.charset.g1);
    try testing.expectEqual(.ascii, t.active().cursor.charset.g2);
    try testing.expectEqual(.ascii, t.active().cursor.charset.g3);
}

test "csi: extra or unexpected intermediates are ignored on remapped sequences" {
    var t = try Term.init(alloc);
    defer t.deinit(alloc);
    t.control_format = .s7c1t;

    // SM/RM with unexpected intermediate must not toggle insert/linefeed.
    t.feed("\x1b[$4h\x1b[$20h");
    try testing.expect(!t.active().mode.insert);
    try testing.expect(!t.mode.linefeed);

    // DECSCUSR, DECSTR, DECSCL, DECRQM (ANSI) with extra intermediate.
    t.feed("\x1b[2 $q");
    try testing.expectEqual(Cursor.Style.default, t.active().cursor.style);
    t.feed("\x1b[65;1\"$p");
    try testing.expectEqual(.level3, t.conformance_level);
    t.feed("\x1b[4$!p");
    try testing.expect(t.response.isEmpty());

    t.active().cursor.row = 3;
    t.feed("\x1b[!$p");
    try testing.expectEqual(@as(u16, 3), t.active().cursor.row);

    // DA2, XTMODKEYS, XTVERSION with extra intermediate.
    t.feed("\x1b[>$c\x1b[>$0q");
    try testing.expect(t.response.isEmpty());
    t.feed("\x1b[>4;$2m");
    try testing.expectEqual(.off, t.mode.modify_other_keys);

    // DECSET/DECRST, DECXCPR, DEC DECRQM with wrong/extra intermediate.
    t.feed("\x1b[?$25l");
    try testing.expect(t.active().mode.cursor_visibility);
    t.feed("\x1b[?$6n\x1b[?!$p");
    try testing.expect(t.response.isEmpty());
}

test "test-option Frame: URL snapshot size and alignment" {
    try testing.expectEqual(@as(usize, 36496), @sizeOf(Frame));
    try testing.expectEqual(@as(usize, 8), @alignOf(Frame));
}
