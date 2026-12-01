const std = @import("std");
const testing = std.testing;

const IntegerSet = @import("flag_set.zig").IntegerSet;

test "IntegerSet: set operations, padding exclusion, and atomic take" {
    const F = packed struct(u8) {
        a: bool = false,
        b: bool = false,
        c: bool = false,
        _: u5 = 0,
    };
    const S = IntegerSet(F);

    comptime std.debug.assert(@sizeOf(S) == 1);

    try testing.expect(S.empty.isEmpty());
    try testing.expectEqual(3, S.full.count());
    try testing.expectEqual(0b111, S.full.toInt());

    var x: S = .{};
    x.bits.a = true;
    const y: S = .{ .bits = .{ .b = true } };

    const u = x.unionWith(y);
    try testing.expectEqual(2, u.count());
    try testing.expect(u.intersectWith(y).eql(y));
    try testing.expect(!u.differenceWith(y).bits.b);
    try testing.expect(u.differenceWith(y).bits.a);
    try testing.expect(x.subsetOf(u) and u.supersetOf(x));

    // complement must not set padding bits
    try testing.expectEqual(0b100, u.complement().toInt());
    try testing.expect(u.xorWith(u).isEmpty());

    var z = x;
    z.setUnion(y);
    try testing.expect(z.eql(u));
    z.setIntersection(x);
    try testing.expect(z.eql(x));

    var m = S.empty;
    m.insert(.a);
    try testing.expect(m.has(.a));
    try testing.expect(!m.has(.b));
    m.insert(.b);
    try testing.expect(m.has(.b));
    m.remove(.a);
    try testing.expect(!m.has(.a));
    try testing.expect(m.has(.b));

    var shared: S.Atomic = .{};
    try testing.expect(shared.peek().isEmpty());
    shared.set(x);
    try testing.expect(shared.peek().bits.a);
    const taken = shared.take();
    try testing.expect(taken.bits.a);
    try testing.expect(shared.peek().isEmpty());
}
