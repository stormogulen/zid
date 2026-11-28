//! ULIDs and UUIDv7s: the same generator, two standard formats.
//!
//!     zig build run-standards

const std = @import("std");
const zid = @import("zid");

const EventKey = zid.RandomOrderedId(.ulid(struct {}));
const SessionId = zid.UuidV7(.{ .tag = struct {}, .name = "SessionId" });

pub fn main(init: std.process.Init) !void {
    var clock = zid.MonotonicClock.init(init.io);
    var random = zid.IoRandom.init(init.io);

    var ulids = zid.RandomGenerator(EventKey, zid.MonotonicClock, zid.IoRandom).init(.{
        .clock = &clock,
        .random = &random,
    });
    var uuids = zid.RandomGenerator(SessionId, zid.MonotonicClock, zid.IoRandom).init(.{
        .clock = &clock,
        .random = &random,
    });

    std.debug.print("ULIDs:\n", .{});
    for (0..3) |_| {
        const key = try ulids.nextRetrying(zid.SpinWait{});
        std.debug.print("  {f}  bytes {x}\n", .{ key.fmtString(), key.toBytes() });
    }

    std.debug.print("UUIDv7s:\n", .{});
    for (0..3) |_| {
        const id = try uuids.nextRetrying(zid.SpinWait{});
        std.debug.print("  {f}  created at {d} ms\n", .{ id.fmtString(), id.unixMillis() });
    }

    // From another system: any case is accepted by parseIgnoreCase.
    const outside = try SessionId.parseIgnoreCase("017F22E2-79B0-7CC3-98C4-DC0C0C07398F");
    std.debug.print("\nRFC 9562 example: {f}\n", .{outside});

    // Not a UUIDv7: a version 4 UUID is rejected, not misread.
    if (SessionId.parse("919108f7-52d1-4320-9bac-f847db4148a8")) |_| {
        unreachable;
    } else |err| {
        std.debug.print("version 4 UUID: error.{s}\n", .{@errorName(err)});
    }
}
