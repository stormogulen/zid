//! Time-ordered ids that need no node id: a timestamp and random bits.
//!
//! The layout TigerBeetle recommends and ULIDs use: the timestamp in the
//! high bits and random bits below it, in one u128. Two generators never
//! have to be told apart by a node id; they stay apart because their
//! random bits differ. That is probabilistic: two generators could issue
//! the same id, but with enough random bits the chance is negligible (see
//! the "Collisions" note in generator.zig).
//!
//! Responsibilities:
//!
//! - Build ids from typed fields (infallible: the field types already
//!   guarantee the values fit).
//! - Accept raw values and strings from outside only after checking that
//!   they could have been produced by this layout.
//! - Decode, compare, order, format, and encode ids, as strings and as
//!   16 big-endian bytes. With the `.ulid` config (48 timestamp bits, 80
//!   random bits, `.epoch = .unix`) both are ULIDs.
//! - Convert between epoch-relative timestamps and Unix milliseconds.
//!
//! Does NOT:
//!
//! - Generate ids, read clocks or draw randomness (see RandomGenerator).

const std = @import("std");
const errors = @import("../errors.zig");
const encoding = @import("../encoding.zig");
const Epoch = @import("../epoch.zig").Epoch;

const codec = encoding.Codec(u128);

pub const RandomConfig = struct {
    /// 48 for TigerBeetle- and ULID-style ids: with a 2025 epoch that
    /// lasts about 8,900 years.
    timestamp_bits: u8,
    /// 80 for TigerBeetle- and ULID-style ids. At least 2: a generator
    /// starts each millisecond with the top random bit clear, so it can
    /// always issue as many ids again before the field runs out.
    random_bits: u8,
    /// Makes ids with otherwise identical configs distinct types.
    tag: type,
    /// What the timestamp counts from. Required, as in `zid.Config`.
    epoch: Epoch,
    /// What `{f}` calls the id. Display only.
    name: []const u8 = "RandomOrderedId",

    /// The ULID layout (https://github.com/ulid/spec): a 48-bit Unix
    /// millisecond timestamp and 80 random bits. Ids of this type are
    /// ULIDs: `toString` writes the ULID string and `toBytes` the ULID
    /// binary form.
    ///
    ///     const OrderKey = zid.RandomOrderedId(.ulid(struct {}));
    pub fn ulid(comptime tag: type) RandomConfig {
        return .{ .timestamp_bits = 48, .random_bits = 80, .tag = tag, .epoch = .unix, .name = "Ulid" };
    }
};

pub fn RandomOrderedId(comptime config: RandomConfig) type {
    const layout_bits = @as(u16, config.timestamp_bits) + config.random_bits;
    comptime {
        if (layout_bits > 128) @compileError("RandomOrderedId layout exceeds 128 bits");
        if (config.timestamp_bits == 0) @compileError("timestamp_bits must be greater than zero");
        if (config.random_bits < 2) {
            @compileError("random_bits must be at least 2: a generator starts each millisecond with the top random bit clear");
        }
    }

    const TimestampInt = std.meta.Int(.unsigned, config.timestamp_bits);
    const RandomInt = std.meta.Int(.unsigned, config.random_bits);

    comptime {
        // Every timestamp must map to a u64 Unix millisecond, as in OrderedId.
        // This also caps the timestamp at 64 bits, since clocks are u64.
        if (std.math.maxInt(TimestampInt) > std.math.maxInt(u64) - config.epoch.unix_millis) {
            @compileError("RandomOrderedId epoch plus the largest timestamp doesn't fit in u64 Unix milliseconds");
        }
    }

    const random_shift: u7 = @intCast(config.random_bits);
    const layout_mask: u128 = if (layout_bits == 128) std.math.maxInt(u128) else (@as(u128, 1) << @intCast(layout_bits)) - 1;

    return enum(u128) {
        /// Always a value `fromParts` could produce: no bits set outside
        /// the layout. Every constructor upholds this.
        _,

        const Self = @This();

        pub const Timestamp = TimestampInt;
        pub const Random = RandomInt;
        pub const Parts = struct {
            timestamp: Timestamp,
            random: Random,
        };

        pub const Layout = struct {
            pub const timestamp_bits = config.timestamp_bits;
            pub const random_bits = config.random_bits;
            pub const total_bits: u8 = @intCast(layout_bits);
            /// The bits of a u128 this layout uses.
            pub const used_mask: u128 = layout_mask;
        };

        pub const epoch: Epoch = config.epoch;
        /// The last Unix millisecond this id type can represent.
        pub const max_unix_millis: u64 = config.epoch.unix_millis + std.math.maxInt(Timestamp);

        comptime {
            std.debug.assert(@sizeOf(Self) == @sizeOf(u128));
        }

        pub fn fromParts(parts: Parts) Self {
            const result: Self = @enumFromInt((@as(u128, parts.timestamp) << random_shift) | parts.random);
            // Pairs with decode(): what goes in must come back out.
            std.debug.assert(std.meta.eql(result.decode(), parts));
            return result;
        }

        /// Builds an id from runtime integers, checking each against its field.
        pub fn fromInts(timestamp_value: u64, random_value: u128) errors.RandomFieldError!Self {
            return fromParts(.{
                .timestamp = std.math.cast(Timestamp, timestamp_value) orelse return error.TimestampOutOfRange,
                .random = std.math.cast(Random, random_value) orelse return error.RandomOutOfRange,
            });
        }

        /// Accepts a raw value from outside, rejecting bits outside the layout.
        pub fn fromRaw(raw_value: u128) errors.RawError!Self {
            if (raw_value & ~layout_mask != 0) return error.ReservedBitsSet;
            return @enumFromInt(raw_value);
        }

        /// The id as an integer: timestamp above random bits.
        pub fn raw(self: Self) u128 {
            return @intFromEnum(self);
        }

        /// The raw value as 16 bytes, most significant first. For the
        /// `.ulid` layout this is the ULID binary form.
        pub fn toBytes(self: Self) [16]u8 {
            var bytes: [16]u8 = undefined;
            std.mem.writeInt(u128, &bytes, self.raw(), .big);
            return bytes;
        }

        /// Accepts 16 big-endian bytes, with the same check as `fromRaw`.
        pub fn fromBytes(bytes: [16]u8) errors.RawError!Self {
            return fromRaw(std.mem.readInt(u128, &bytes, .big));
        }

        /// The timestamp and random fields.
        pub fn decode(self: Self) Parts {
            std.debug.assert(self.raw() & ~layout_mask == 0);
            return .{
                .timestamp = @truncate(self.raw() >> random_shift),
                .random = @truncate(self.raw()),
            };
        }

        /// Milliseconds since `epoch`.
        pub fn timestamp(self: Self) Timestamp {
            return self.decode().timestamp;
        }

        /// The random field: fresh bits, or a count up from them.
        pub fn random(self: Self) Random {
            return self.decode().random;
        }

        /// When this id was created, in Unix milliseconds.
        pub fn unixMillis(self: Self) u64 {
            return unixMillisFromTimestamp(self.timestamp());
        }

        /// The timestamp field for a Unix millisecond; fails before the
        /// epoch or past `max_unix_millis`.
        pub fn timestampFromUnixMillis(unix_millis: u64) errors.TimestampError!Timestamp {
            if (unix_millis < epoch.unix_millis) return error.BeforeEpoch;
            return std.math.cast(Timestamp, unix_millis - epoch.unix_millis) orelse error.TimestampOverflow;
        }

        /// The Unix millisecond a timestamp field stands for.
        pub fn unixMillisFromTimestamp(at: Timestamp) u64 {
            return epoch.unix_millis + at;
        }

        /// Whether two ids are the same value.
        pub fn eql(self: Self, other: Self) bool {
            return self == other;
        }

        /// Orders ids by timestamp, then random bits. For ids from one
        /// generator that is the order they were issued in; across
        /// generators it is chronological to the millisecond.
        pub fn order(self: Self, other: Self) std.math.Order {
            return std.math.order(self.raw(), other.raw());
        }

        /// For `std.mem.sort`: ascending, in `order`'s order.
        pub fn lessThan(context: void, a: Self, b: Self) bool {
            _ = context;
            return a.order(b) == .lt;
        }

        /// The smallest id any generator can produce at `at`.
        pub fn minAt(at: Timestamp) Self {
            return fromParts(.{ .timestamp = at, .random = 0 });
        }

        /// The largest id any generator can produce at `at`.
        pub fn maxAt(at: Timestamp) Self {
            return fromParts(.{ .timestamp = at, .random = std.math.maxInt(Random) });
        }

        /// Length of the string `toString` produces: 26 characters.
        pub const encoded_len = codec.encoded_len;

        /// Fixed-width, sort-preserving string; see `OrderedId.toString`.
        pub fn toString(self: Self) [encoded_len]u8 {
            return codec.encode(self.raw());
        }

        /// Decodes a string produced by `toString`. Strict, like `OrderedId.parse`.
        pub fn parse(s: []const u8) errors.ParseError!Self {
            return fromRaw(try codec.decode(s));
        }

        /// Like `parse`, but accepts lowercase letters too, as the ULID
        /// spec requires of readers. `I`, `L`, `O` and `U` are still
        /// rejected (see encoding.zig).
        pub fn parseIgnoreCase(s: []const u8) errors.ParseError!Self {
            if (s.len != encoded_len) return error.InvalidLength;
            var upper: [encoded_len]u8 = undefined;
            return parse(std.ascii.upperString(&upper, s));
        }

        /// Writes the `toString` form.
        pub fn writeString(self: Self, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            try writer.writeAll(&self.toString());
        }

        /// `{f}` with this prints the `toString` form alone.
        pub fn fmtString(self: Self) std.fmt.Alt(Self, writeString) {
            return .{ .data = self };
        }

        /// `{f}`: the name, the raw value and the decoded fields.
        pub fn format(self: Self, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            const parts = self.decode();
            try writer.print("{s}({d})[t={d},r=0x{x}]", .{ config.name, self.raw(), parts.timestamp, parts.random });
        }
    };
}

const TestId = RandomOrderedId(.{ .timestamp_bits = 48, .random_bits = 80, .tag = struct {}, .epoch = .unix });

test "fields round trip and sit where the layout says" {
    const id = TestId.fromParts(.{ .timestamp = 1234, .random = 0xABCDEF });
    try std.testing.expectEqual(1234, id.timestamp());
    try std.testing.expectEqual(0xABCDEF, id.random());
    try std.testing.expectEqual((@as(u128, 1234) << 80) | 0xABCDEF, id.raw());
}

test "ids order by timestamp, then random bits" {
    const a = TestId.fromParts(.{ .timestamp = 10, .random = std.math.maxInt(TestId.Random) });
    const b = TestId.fromParts(.{ .timestamp = 11, .random = 0 });
    const c = TestId.fromParts(.{ .timestamp = 11, .random = 1 });
    try std.testing.expectEqual(.lt, a.order(b));
    try std.testing.expectEqual(.lt, b.order(c));
    try std.testing.expect(TestId.minAt(11).order(b) != .gt and c.order(TestId.maxAt(11)) == .lt);
}

test "fromInts and fromRaw reject what doesn't fit" {
    try std.testing.expectError(error.TimestampOutOfRange, TestId.fromInts(1 << 48, 0));
    try std.testing.expectError(error.RandomOutOfRange, TestId.fromInts(0, 1 << 80));

    const Small = RandomOrderedId(.{ .timestamp_bits = 20, .random_bits = 20, .tag = struct {}, .epoch = .unix });
    try std.testing.expectError(error.ReservedBitsSet, Small.fromRaw(1 << 40));
    _ = try Small.fromRaw((1 << 40) - 1);
}

test "a 48/80 id with the Unix epoch encodes as a ULID" {
    // From the ULID spec: the largest ULID, and its timestamp field.
    const max = TestId.fromParts(.{
        .timestamp = std.math.maxInt(TestId.Timestamp),
        .random = std.math.maxInt(TestId.Random),
    });
    try std.testing.expectEqualStrings("7ZZZZZZZZZZZZZZZZZZZZZZZZZ", &max.toString());
    try std.testing.expectEqual(std.math.maxInt(u48), max.unixMillis());
}

const Ulid = RandomOrderedId(.ulid(struct {}));

test "ULID spec: the timestamp of the seed-time example" {
    // From the ULID reference implementation: ulid(1469918176385) starts with 01ARYZ6S41.
    const id = Ulid.fromParts(.{ .timestamp = 1_469_918_176_385, .random = 0 });
    try std.testing.expectEqualStrings("01ARYZ6S41", id.toString()[0..10]);
    const parsed = try Ulid.parse("01ARYZ6S41TSV4RRFFQ69G5FAV");
    try std.testing.expectEqual(1_469_918_176_385, parsed.unixMillis());
}

test "ULID spec: monotonic ids in one millisecond count up by one, with carry" {
    // The spec's monotonicity example.
    const sequence = [_][]const u8{
        "01BX5ZZKBKACTAV9WEVGEMMVRY",
        "01BX5ZZKBKACTAV9WEVGEMMVRZ",
        "01BX5ZZKBKACTAV9WEVGEMMVS0",
        "01BX5ZZKBKACTAV9WEVGEMMVS1",
    };
    for (sequence[0 .. sequence.len - 1], sequence[1..]) |earlier, later| {
        const a = try Ulid.parse(earlier);
        const b = try Ulid.parse(later);
        try std.testing.expectEqual(a.timestamp(), b.timestamp());
        try std.testing.expectEqual(a.random() + 1, b.random());
    }
}

test "ULID spec: the largest ULID; anything above it is rejected" {
    try std.testing.expectEqual(std.math.maxInt(u128), (try Ulid.parse("7ZZZZZZZZZZZZZZZZZZZZZZZZZ")).raw());
    try std.testing.expectError(error.ValueTooLarge, Ulid.parse("80000000000000000000000000"));
}

test "ULID binary form: 16 big-endian bytes" {
    // Bytes from the Elixir `ulid` package's docs (timestamp 1469918176385);
    // the string from an independent Python encoder.
    const bytes = [16]u8{ 1, 86, 61, 243, 100, 129, 149, 125, 206, 44, 55, 150, 198, 186, 71, 79 };
    const id = try Ulid.fromBytes(bytes);
    try std.testing.expectEqual(1_469_918_176_385, id.unixMillis());
    try std.testing.expectEqualStrings("01ARYZ6S41JNYWWB1QJV3BMHTF", &id.toString());
    try std.testing.expectEqualSlices(u8, &bytes, &id.toBytes());

    const Small = RandomOrderedId(.{ .timestamp_bits = 20, .random_bits = 20, .tag = struct {}, .epoch = .unix });
    var too_wide: [16]u8 = @splat(0);
    too_wide[10] = 1; // bit 40
    try std.testing.expectError(error.ReservedBitsSet, Small.fromBytes(too_wide));
}

test "parse is strict; parseIgnoreCase accepts lowercase" {
    try std.testing.expectError(error.InvalidCharacter, Ulid.parse("01arz3ndektsv4rrffq69g5fav"));
    try std.testing.expectEqual(try Ulid.parse("01ARZ3NDEKTSV4RRFFQ69G5FAV"), try Ulid.parseIgnoreCase("01arz3ndektsv4rrffq69g5fav"));
    try std.testing.expectError(error.InvalidCharacter, Ulid.parseIgnoreCase("01arz3ndektsv4rrffq69g5fai"));
    try std.testing.expectError(error.InvalidLength, Ulid.parseIgnoreCase("01arz3"));
}

test "toString and parse round trip; parse is strict" {
    const id = TestId.fromParts(.{ .timestamp = 1_735_689_600_000, .random = 42 });
    const text = id.toString();
    try std.testing.expect(id.eql(try TestId.parse(&text)));
    try std.testing.expectError(error.InvalidLength, TestId.parse("TOOSHORT"));
    try std.testing.expectError(error.InvalidCharacter, TestId.parse("0" ** 25 ++ "a"));
}

test "format uses the name and shows the random bits in hex" {
    const Named = RandomOrderedId(.{ .timestamp_bits = 48, .random_bits = 80, .tag = struct {}, .epoch = .unix, .name = "OrderKey" });
    var buf: [128]u8 = undefined;
    const text = try std.fmt.bufPrint(&buf, "{f}", .{Named.fromParts(.{ .timestamp = 7, .random = 255 })});
    try std.testing.expect(std.mem.startsWith(u8, text, "OrderKey("));
    try std.testing.expect(std.mem.endsWith(u8, text, ")[t=7,r=0xff]"));
}

test "max_unix_millis: a 2025 epoch with 48 bits lasts thousands of years" {
    const AppId = RandomOrderedId(.{ .timestamp_bits = 48, .random_bits = 80, .tag = struct {}, .epoch = .fromUnixMillis(1_735_689_600_000) });
    try std.testing.expectEqual(1_735_689_600_000 + (1 << 48) - 1, AppId.max_unix_millis);
    try std.testing.expectError(error.BeforeEpoch, AppId.timestampFromUnixMillis(0));
}
