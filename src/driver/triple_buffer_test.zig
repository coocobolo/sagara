const std = @import("std");
const testing = std.testing;

const triple_buffer = @import("triple_buffer.zig");
const test_option = @import("../term/test_fixtures.zig").test_option;

test "TripleBuffer: bidirectional handoff preserves multi-field frame coherence" {
    const TB = triple_buffer.Buffer(test_option);

    var tb: TB = try .init(testing.allocator);
    defer tb.deinit(testing.allocator);

    const iterations: u32 = 50_000;
    const last_cell = test_option.max_rows * test_option.max_cols - 1;

    const Context = struct {
        tb: *TB,
        done: std.atomic.Value(bool),
        read_count: usize,
        last_seen_gen: u32,

        fn producer(ctx: *@This()) void {
            var i: u32 = 1;
            while (i <= iterations) : (i += 1) {
                const fill = ctx.tb.getFillFrame();
                const cp: u21 = @intCast('A' + (i % 26));
                fill.generation = i;
                fill.cells[0].codepoint = cp;
                fill.cells[last_cell].codepoint = cp;
                ctx.tb.publish();
            }
            ctx.done.store(true, .release);
        }

        fn consumer(ctx: *@This()) void {
            while (!ctx.done.load(.acquire) or ctx.tb.hasNew()) {
                if (ctx.tb.acquireLatest()) |f| {
                    ctx.read_count += 1;
                    const gen = f.generation;
                    const expected: u21 = @intCast('A' + (gen % 26));
                    std.debug.assert(gen >= ctx.last_seen_gen);
                    std.debug.assert(f.cells[0].codepoint == expected);
                    std.debug.assert(f.cells[last_cell].codepoint == expected);
                    ctx.last_seen_gen = gen;
                }
            }
        }
    };

    var ctx: Context = .{
        .tb = &tb,
        .done = .init(false),
        .read_count = 0,
        .last_seen_gen = 0,
    };

    const prod = try std.Thread.spawn(.{}, Context.producer, .{&ctx});
    const cons = try std.Thread.spawn(.{}, Context.consumer, .{&ctx});
    prod.join();
    cons.join();

    try testing.expect(ctx.read_count > 0);
    try testing.expectEqual(iterations, ctx.last_seen_gen);
}
