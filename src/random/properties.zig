//! Property and fuzz tests for RandomOrderedId, UuidV7 and RandomGenerator.
//!
//! The generator is checked against an independent model that states
//! the rules directly: it remembers where the current millisecond started
//! and how many ids it has handed out since, instead of adding one to
//! the last id like `successor` does. Both read the same seeded random
//! stream, so every id is predictable.

const std = @import("std");
const errors = @import("../errors.zig");
const clock = @import("../clock.zig");
const RandomOrderedId = @import("id.zig").RandomOrderedId;
const RandomGenerator = @import("generator.zig").RandomGenerator;
const UuidV7 = @import("../uuid/id.zig").UuidV7;

const layouts = [_]type{
    RandomOrderedId(.{ .timestamp_bits = 48, .random_bits = 80, .tag = struct {}, .epoch = .unix }),
    // Tiny fields: the random bits run out and the timestamp overflows.
    RandomOrderedId(.{ .timestamp_bits = 4, .random_bits = 2, .tag = struct {}, .epoch = .unix }),
    // A late epoch, so walks also reach BeforeEpoch.
    RandomOrderedId(.{ .timestamp_bits = 10, .random_bits = 6, .tag = struct {}, .epoch = .fromUnixMillis(5_000) }),
    // The largest timestamp a u64 clock can reach.
    RandomOrderedId(.{ .timestamp_bits = 64, .random_bits = 2, .tag = struct {}, .epoch = .unix }),
    RandomOrderedId(.{ .timestamp_bits = 41, .random_bits = 23, .tag = struct {}, .epoch = .fromUnixMillis(1_735_689_600_000) }),
    // Version and variant bits sit between the random bits.
    UuidV7(.{ .tag = struct {} }),
};

fn Model(comptime Id: type) type {
    return struct {
        const Self = @This();

        prng: std.Random.DefaultPrng,
        tolerance: u64,
        /// The millisecond of the last id (epoch-relative), and where its
        /// random bits started and how many ids have been handed out in it.
        current: ?u64 = null,
        start: u128 = 0,
        count: u128 = 0,

        /// Fresh starts are uniform over the lower half of the field.
        const half_range: u128 = (@as(u128, std.math.maxInt(Id.Random)) >> 1) + 1;

        fn next(self: *Self, clock_unix_millis: u64) errors.NextError!Id {
            // One draw per call, before anything can fail.
            var bytes: [16]u8 = undefined;
            self.prng.fill(&bytes);
            const drawn = std.mem.readInt(u128, &bytes, .little) % half_range;

            if (clock_unix_millis < Id.epoch.unix_millis) return error.BeforeEpoch;
            var millisecond = clock_unix_millis - Id.epoch.unix_millis;
            if (millisecond > std.math.maxInt(Id.Timestamp)) return error.TimestampOverflow;

            if (self.current) |current| {
                if (millisecond < current) {
                    if (current - millisecond > self.tolerance) return error.ClockMovedBackwards;
                    millisecond = current;
                }
                if (millisecond == current) {
                    const random = self.start + self.count;
                    if (random > std.math.maxInt(Id.Random)) return error.SequenceExhausted;
                    self.count += 1;
                    return Id.fromInts(millisecond, random) catch unreachable;
                }
            }

            self.current = millisecond;
            self.start = drawn;
            self.count = 1;
            return Id.fromInts(millisecond, drawn) catch unreachable;
        }
    };
}

const Outcomes = struct {
    issued: usize = 0,
    exhausted: usize = 0,
    backwards: usize = 0,
    before_epoch: usize = 0,
    overflow: usize = 0,

    fn record(self: *Outcomes, comptime Id: type, outcome: errors.NextError!Id) void {
        if (outcome) |_| {
            self.issued += 1;
        } else |err| switch (err) {
            error.SequenceExhausted => self.exhausted += 1,
            error.ClockMovedBackwards => self.backwards += 1,
            error.BeforeEpoch => self.before_epoch += 1,
            error.TimestampOverflow => self.overflow += 1,
        }
    }
};

/// The next clock reading in a walk, chosen by `r`; the same shape as the
/// OrderedId property tests use.
fn clockStep(comptime Id: type, previous: u64, r: u64) u64 {
    const amount = (r >> 8) % 4 + 1;
    return switch (r % 16) {
        0...7 => previous,
        8...11 => previous +| amount,
        12...14 => previous -| amount,
        else => jump: {
            const near_end = (r >> 16) & 1 == 1;
            const base = if (near_end) Id.max_unix_millis else Id.epoch.unix_millis;
            break :jump (base -| 4) +| ((r >> 17) % 8);
        },
    };
}

fn checkAgainstModel(comptime Id: type, tolerance: u64, seed: u64, readings: []const u64, outcomes: *Outcomes) !void {
    var model: Model(Id) = .{ .prng = .init(seed), .tolerance = tolerance };

    var manual = clock.ManualClock{};
    var prng: std.Random.DefaultPrng = .init(seed);
    var gen = RandomGenerator(Id, clock.ManualClock, std.Random.DefaultPrng).init(.{
        .clock = &manual,
        .random = &prng,
        .clock_skew_tolerance_ms = tolerance,
    });

    for (readings) |now| {
        const expected = model.next(now);
        outcomes.record(Id, expected);

        manual.set(now);
        const actual = gen.next();
        if (expected) |id| {
            try std.testing.expectEqual(id, try actual);
        } else |err| {
            try std.testing.expectError(err, actual);
        }
    }
}

test "property: RandomGenerator matches an independent model on every layout" {
    var prng: std.Random.DefaultPrng = .init(0x7a2d0);
    const random = prng.random();

    var outcomes: Outcomes = .{};
    var readings: [2_000]u64 = undefined;

    inline for (layouts) |Id| {
        for ([_]u64{ 0, 2 }) |tolerance| {
            var now = Id.epoch.unix_millis;
            for (&readings) |*reading| {
                now = clockStep(Id, now, random.int(u64));
                reading.* = now;
            }
            try checkAgainstModel(Id, tolerance, random.int(u64), &readings, &outcomes);
        }
    }

    try std.testing.expect(outcomes.issued > 0);
    try std.testing.expect(outcomes.exhausted > 0);
    try std.testing.expect(outcomes.backwards > 0);
    try std.testing.expect(outcomes.before_epoch > 0);
    try std.testing.expect(outcomes.overflow > 0);
}

test "property: raw order, string order and field order agree" {
    var prng: std.Random.DefaultPrng = .init(0x5027);
    const random = prng.random();

    inline for (layouts) |Id| {
        for (0..5_000) |_| {
            const a: Id.Parts = .{ .timestamp = random.int(Id.Timestamp), .random = random.int(Id.Random) };
            const b: Id.Parts = .{ .timestamp = random.int(Id.Timestamp), .random = random.int(Id.Random) };
            const by_timestamp = std.math.order(a.timestamp, b.timestamp);
            const expected = if (by_timestamp != .eq) by_timestamp else std.math.order(a.random, b.random);

            const x = Id.fromParts(a);
            const y = Id.fromParts(b);
            try std.testing.expectEqual(expected, x.order(y));
            try std.testing.expectEqual(expected, std.mem.order(u8, &x.toString(), &y.toString()));
            try std.testing.expect(x.eql(try Id.parse(&x.toString())));
        }
    }
}

const max_steps = 256;

/// A corpus entry in the raw form `Smith` reads: the setup value, then per
/// step a 0 byte (`eos()`: not done) and the step's value, every value as
/// 8 little-endian bytes. The input ending is `eos()`'s "done".
fn entry(buffer: []u8, setup: u64, random: std.Random) []const u8 {
    std.mem.writeInt(u64, buffer[0..8], setup, .little);
    var len: usize = 8;
    for (0..max_steps) |_| {
        buffer[len] = 0;
        std.mem.writeInt(u64, buffer[len + 1 ..][0..8], random.int(u64), .little);
        len += 9;
    }
    return buffer[0..len];
}

test "fuzz: RandomGenerator matches the model for any clock walk and seed" {
    const entry_len = 8 + max_steps * 9;
    const entry_count = layouts.len * 4;
    var buffers: [entry_count][entry_len]u8 = undefined;
    var corpus: [entry_count][]const u8 = undefined;

    var prng: std.Random.DefaultPrng = .init(0xf0221);
    for (&buffers, &corpus, 0..) |*buffer, *slot, i| {
        // Low byte: layout. Next byte: tolerance. The rest: the seed.
        const setup = (i % layouts.len) | ((i / layouts.len) << 8) | (prng.random().int(u64) << 16);
        slot.* = entry(buffer, setup, prng.random());
    }

    try std.testing.fuzz({}, fuzzModel, .{ .corpus = &corpus });
}

fn fuzzModel(context: void, smith: *std.testing.Smith) anyerror!void {
    _ = context;
    const setup = smith.value(u64);
    const which = (setup & 0xff) % layouts.len;
    const tolerance = ((setup >> 8) & 0xff) % 4;
    const seed = setup >> 16;

    var readings: [max_steps]u64 = undefined;
    var outcomes: Outcomes = .{};

    inline for (layouts, 0..) |Id, i| {
        if (which == i) {
            var len: usize = 0;
            var now = Id.epoch.unix_millis;
            while (len < readings.len and !smith.eos()) : (len += 1) {
                now = clockStep(Id, now, smith.value(u64));
                readings[len] = now;
            }
            try checkAgainstModel(Id, tolerance, seed, readings[0..len], &outcomes);
        }
    }
}

// ------------------------------------------------- Parsing and raw input

/// Both of the fuzz targets below first pick one of `layouts` from their
/// first input value, as in properties.zig.
fn layoutIndex(smith: *std.testing.Smith) usize {
    return smith.valueRangeLessThan(u8, 0, layouts.len);
}

/// `Smith` reads every scalar as 8 little-endian bytes, whatever its
/// type, so a corpus entry's layout selector takes 8 bytes too.
fn layoutPrefix(comptime which: u8) [8]u8 {
    return @bitCast(std.mem.nativeToLittle(u64, which));
}

/// The layout selector, then the little-endian u32 length and the bytes
/// that `smith.slice` reads.
fn sliceEntry(comptime which: u8, comptime bytes: []const u8) []const u8 {
    const len: [4]u8 = @bitCast(std.mem.nativeToLittle(u32, bytes.len));
    return &(layoutPrefix(which) ++ len ++ bytes[0..bytes.len].*);
}

const uuid_index = layouts.len - 1;
const Uuid = layouts[uuid_index];

/// Whether `Id` is the UuidV7 layout: the only one whose valid values
/// aren't simply "no bits outside used_mask".
fn isUuid(comptime Id: type) bool {
    return Id == Uuid;
}

/// The reference for which raw values a layout accepts, written from
/// the formats' definitions rather than from the code under test.
fn producible(comptime Id: type, raw: u128) bool {
    if (comptime isUuid(Id)) {
        const version = (raw >> 76) & 0xF;
        const variant = (raw >> 62) & 0b11;
        return version == 7 and variant == 0b10;
    }
    return raw & ~Id.Layout.used_mask == 0;
}

// Evaluated at compile time. Every layout gets its largest id as text and
// as bytes; the UUID layout gets the RFC example in both cases and a
// version 4 UUID; a few malformed strings round it off.
const string_corpus = blk: {
    @setEvalBranchQuota(100_000);
    var entries: [layouts.len * 2 + 6][]const u8 = undefined;
    var n: usize = 0;
    for (layouts, 0..) |Id, i| {
        const largest = Id.maxAt(std.math.maxInt(Id.Timestamp));
        entries[n] = sliceEntry(i, &largest.toString());
        entries[n + 1] = sliceEntry(i, &largest.toBytes());
        n += 2;
    }
    entries[n] = sliceEntry(uuid_index, "017f22e2-79b0-7cc3-98c4-dc0c0c07398f");
    entries[n + 1] = sliceEntry(uuid_index, "017F22E2-79B0-7CC3-98C4-DC0C0C07398F");
    entries[n + 2] = sliceEntry(uuid_index, "919108f7-52d1-4320-9bac-f847db4148a8");
    entries[n + 3] = sliceEntry(0, "01arz3ndektsv4rrffq69g5fav");
    entries[n + 4] = sliceEntry(0, "80000000000000000000000000");
    entries[n + 5] = sliceEntry(0, "01ARZ3NDEKTSV4RRFFQ69G5FAI");
    n += 6;
    const result: [n][]const u8 = entries[0..n].*;
    break :blk result;
};

test "fuzz: parse, parseIgnoreCase and fromBytes never misread input" {
    try std.testing.fuzz({}, fuzzStrings, .{ .corpus = &string_corpus });
}

fn fuzzStrings(context: void, smith: *std.testing.Smith) anyerror!void {
    _ = context;
    const which = layoutIndex(smith);
    var buf: [48]u8 = undefined;
    const input = buf[0..smith.slice(&buf)];

    inline for (layouts, 0..) |Id, i| {
        if (which == i) {
            try checkParse(Id, input);
            try checkParseIgnoreCase(Id, input);
            if (input.len == 16) try checkFromBytes(Id, input[0..16].*);
        }
    }
}

fn checkParse(comptime Id: type, input: []const u8) !void {
    const id = Id.parse(input) catch |err| switch (err) {
        // Rejecting is always allowed; misreading is not.
        inline else => return,
    };
    // Anything parse accepts is a value the layout can produce, and
    // exactly what toString writes for it.
    try std.testing.expect(producible(Id, id.raw()));
    try std.testing.expect(id.eql(Id.fromParts(id.decode())));
    try std.testing.expectEqualStrings(input, &id.toString());
}

fn checkParseIgnoreCase(comptime Id: type, input: []const u8) !void {
    var upper: [48]u8 = undefined;
    var lower: [48]u8 = undefined;
    const as_upper = std.ascii.upperString(upper[0..input.len], input);
    const as_lower = std.ascii.lowerString(lower[0..input.len], input);

    if (Id.parseIgnoreCase(input)) |id| {
        // The same id as strict parsing of the canonical case, and the
        // input differs from toString only in case.
        try std.testing.expect(std.ascii.eqlIgnoreCase(input, &id.toString()));
        try std.testing.expect(id.eql(try Id.parse(&id.toString())));
    } else |err| switch (err) {
        // Rejected in any case: no case of the input parses strictly.
        inline else => {
            try std.testing.expect(std.meta.isError(Id.parse(as_upper)));
            try std.testing.expect(std.meta.isError(Id.parse(as_lower)));
        },
    }
}

fn checkFromBytes(comptime Id: type, bytes: [16]u8) !void {
    const raw = std.mem.readInt(u128, &bytes, .big);
    if (Id.fromBytes(bytes)) |id| {
        try std.testing.expect(producible(Id, raw));
        try std.testing.expectEqual(raw, id.raw());
        try std.testing.expectEqualSlices(u8, &bytes, &id.toBytes());
    } else |err| switch (err) {
        inline else => try std.testing.expect(!producible(Id, raw)),
    }
}

test "property: fromRaw and fromBytes accept exactly the producible values" {
    var prng: std.Random.DefaultPrng = .init(0xb17e5);
    const random = prng.random();

    inline for (layouts) |Id| {
        for (0..5_000) |i| {
            // Fully random values, and valid ids with one bit flipped, so
            // both sides of every check are reached.
            const raw = if (i % 2 == 0)
                random.int(u128)
            else
                Id.fromParts(.{ .timestamp = random.int(Id.Timestamp), .random = random.int(Id.Random) }).raw() ^
                    (@as(u128, 1) << random.int(u7));

            var bytes: [16]u8 = undefined;
            std.mem.writeInt(u128, &bytes, raw, .big);
            try checkFromBytes(Id, bytes);

            if (Id.fromRaw(raw)) |id| {
                try std.testing.expect(producible(Id, raw));
                try std.testing.expectEqual(raw, Id.fromParts(id.decode()).raw());
            } else |err| switch (err) {
                inline else => try std.testing.expect(!producible(Id, raw)),
            }
        }
    }
}
