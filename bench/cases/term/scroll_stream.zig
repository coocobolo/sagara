//! Full-stream scroll benchmark: feeds 64 KiB scrolling payloads through
//! `Terminal.feed` (UTF-8, VT parser, dispatcher, and `Screen.scrollUp`)
//! without kernel PTY `n_tty` (`ONLCR`) throttling.
//!
//! Complements `scroll.zig`, which times isolated `Screen.scrollUp(1)` calls.
//! Payloads use `\r\n` (or CSI `SU`) directly so the measured time reflects
//! Sagara's full emulation pipeline across full-screen and DECSTBM scroll regions.

const std = @import("std");

const Io = std.Io;
const Allocator = std.mem.Allocator;

const sagara = @import("sagara");

const support = @import("../../support.zig");
const Options = support.Options;
const Result = support.Result;

const term = @import("root.zig");

const option = sagara.App.terminal_option;
const Term = sagara.terminal.Terminal(option);

const rows = 24;
const cols = 80;
const payload_bytes: usize = 64 * 1024;

const Pattern = enum {
    /// `"y\r\n"` — maximum scroll frequency per byte (mirrors `vtebench scrolling*`).
    short_line,
    /// 78 printable ASCII bytes + `"\r\n"` — full-width lines (`scrolling_fullscreen`).
    full_line,
    /// `"\x1b[1S"` — CSI SU scroll-up with zero newline bytes.
    csi_su,
};

const Case = struct {
    name: []const u8,
    top: usize = 1,
    bottom: usize = rows,
    pattern: Pattern = .short_line,
};

const cases = [_]Case{
    .{ .name = "full", .top = 1, .bottom = rows, .pattern = .short_line },
    .{ .name = "bottom_region", .top = 2, .bottom = rows, .pattern = .short_line },
    .{ .name = "top_region", .top = 1, .bottom = rows - 1, .pattern = .short_line },
    .{ .name = "small_region", .top = 21, .bottom = rows, .pattern = .short_line },
    .{ .name = "fullscreen_80", .top = 1, .bottom = rows, .pattern = .full_line },
    .{ .name = "csi_su", .top = 1, .bottom = rows, .pattern = .csi_su },
};

const Context = struct {
    t: *Term,
    bytes: []const u8,

    fn pass(ctx: *Context) !void {
        ctx.t.feed(ctx.bytes);
        std.mem.doNotOptimizeAway(&ctx.t.active().cursor);
    }
};

fn buildPayload(gpa: Allocator, pattern: Pattern) ![]u8 {
    var buf = try gpa.alloc(u8, payload_bytes);
    errdefer gpa.free(buf);

    switch (pattern) {
        .short_line => {
            const unit = "y\r\n";
            var i: usize = 0;
            while (i + unit.len <= buf.len) : (i += unit.len) {
                @memcpy(buf[i..][0..unit.len], unit);
            }
            @memset(buf[i..], 'y');
        },
        .full_line => {
            var line: [cols]u8 = undefined;
            for (0..cols - 2) |c| {
                line[c] = @intCast('A' + (c % 26));
            }
            line[cols - 2] = '\r';
            line[cols - 1] = '\n';
            var i: usize = 0;
            while (i + line.len <= buf.len) : (i += line.len) {
                @memcpy(buf[i..][0..line.len], &line);
            }
            @memset(buf[i..], 'A');
        },
        .csi_su => {
            const unit = "\x1b[1S";
            var i: usize = 0;
            while (i + unit.len <= buf.len) : (i += unit.len) {
                @memcpy(buf[i..][0..unit.len], unit);
            }
            @memset(buf[i..], ' ');
        },
    }
    return buf;
}

fn createTerm(gpa: Allocator, case: Case) !*Term {
    const t = try gpa.create(Term);
    errdefer gpa.destroy(t);
    t.* = try Term.init(gpa);
    t.resize(rows, cols);
    t.active().setScrollRegion(case.top, case.bottom);
    // Position cursor on the bottom line of the scroll region so every LF scrolls.
    var setup: [32]u8 = undefined;
    const cup = std.fmt.bufPrint(&setup, "\x1b[{d};1H", .{case.bottom}) catch unreachable;
    t.feed(cup);
    return t;
}

fn destroyTerm(gpa: Allocator, t: *Term) void {
    t.deinit(gpa);
    gpa.destroy(t);
}

fn checksum(gpa: Allocator, case: Case, bytes: []const u8) !u64 {
    const t = try createTerm(gpa, case);
    defer destroyTerm(gpa, t);
    t.feed(bytes);
    t.end();
    return term.fingerprint(t.active());
}

pub fn run(io: Io, gpa: Allocator, opts: Options, results: *std.ArrayList(Result)) !void {
    inline for (cases) |case| {
        if (support.allowed(opts.filter, "scroll_stream", case.name)) {
            const bytes = try buildPayload(gpa, case.pattern);
            defer gpa.free(bytes);

            const fp = try checksum(gpa, case, bytes);

            const t = try createTerm(gpa, case);
            defer destroyTerm(gpa, t);

            var ctx: Context = .{ .t = t, .bytes = bytes };
            const iterations = opts.iterationsFor(bytes.len);
            var stats = try support.run(gpa, io, Context.pass, &ctx, iterations, opts.samples, bytes.len);
            defer stats.deinit(gpa);

            std.debug.print("{s:<40} {f}  checksum={x}\n", .{ "scroll_stream/" ++ case.name, stats, fp });
            try results.append(gpa, stats.toResult(term.suite ++ ".scroll_stream", case.name, fp));
        }
    }
}
