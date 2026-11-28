//! URL churn benchmark: a saturated URL table and a full scrollback, then
//! ED 2 plus one unique OSC 8 URI per iteration. This measures the combined
//! style/URL sweep that a full-table miss triggers, including the mark pass
//! over every live row that ED 2 leaves in scrollback.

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

const fill_lines: usize = 5000;
const prime_links: usize = 1024;
const iterations: u64 = 64;
const bytes_per_iteration: u64 = 64;

const Context = struct {
    t: *Term,
    next: u64 = 0,

    fn pass(ctx: *Context) !void {
        var buf: [48]u8 = undefined;
        const uri = try std.fmt.bufPrint(&buf, "https://churn.example/{d}", .{ctx.next});
        ctx.t.feed("\x1b[2J");
        ctx.t.feed("\x1b]8;;");
        ctx.t.feed(uri);
        ctx.t.feed("\x07X");
        ctx.next += 1;
        std.mem.doNotOptimizeAway(&ctx.t.active().cursor);
    }
};

fn createTerm(gpa: Allocator) !*Term {
    const t = try gpa.create(Term);
    errdefer gpa.destroy(t);
    t.* = try Term.init(gpa);

    // Fill scrollback so the sweep's mark pass walks the whole live ring.
    var i: usize = 0;
    while (i < fill_lines) : (i += 1) t.feed("x\r\n");

    // Saturate the URL table before timing; ED 2 then re-arms the sweep.
    var buf: [48]u8 = undefined;
    i = 0;
    while (i < prime_links) : (i += 1) {
        const uri = try std.fmt.bufPrint(&buf, "https://prime.example/{d}", .{i});
        t.feed("\x1b]8;;");
        t.feed(uri);
        t.feed("\x07");
    }
    return t;
}

fn destroyTerm(gpa: Allocator, t: *Term) void {
    t.deinit(gpa);
    gpa.destroy(t);
}

fn checksum(gpa: Allocator) !u64 {
    const t = try createTerm(gpa);
    defer destroyTerm(gpa, t);
    var ctx: Context = .{ .t = t };
    try ctx.pass();
    return term.fingerprint(t.active());
}

pub fn run(io: Io, gpa: Allocator, opts: Options, results: *std.ArrayList(Result)) !void {
    if (!support.allowed(opts.filter, "link_churn", "sweep")) return;
    const fp = try checksum(gpa);

    const t = try createTerm(gpa);
    defer destroyTerm(gpa, t);
    var ctx: Context = .{ .t = t };
    var stats = try support.run(gpa, io, Context.pass, &ctx, iterations, opts.samples, bytes_per_iteration);
    defer stats.deinit(gpa);

    std.debug.print("{s:<40} {f}  checksum={x}\n", .{ "link_churn/sweep", stats, fp });
    try results.append(gpa, stats.toResult(term.suite ++ ".link_churn", "sweep", fp));
}
