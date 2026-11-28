//! UUID version 7 (RFC 9562, section 5.7): a Unix-millisecond timestamp
//! and random bits, with the version and variant bits a UUID requires.
//!
//!     |  48 bits   | 4  | 12 bits | 2 |      62 bits      |
//!     | unix_ts_ms | 0x7| rand_a  |10 |      rand_b       |
//!
//! zid treats rand_a and rand_b as one 74-bit random field, so a UuidV7
//! has the same shape as a `RandomOrderedId`: `Parts{ timestamp, random }`,
//! the same constructors and checks, and it works with `RandomGenerator`.
//! That generator starts each millisecond from fresh random bits and adds
//! one within it, which is RFC 9562's "monotonic random" method
//! (section 6.2, method 2).
//!
//! Responsibilities:
//!
//! - Build ids from typed fields; the version and variant bits are always
//!   set, so every value is a valid UUIDv7.
//! - Accept raw values, bytes and strings from outside only after checking
//!   the version and variant.
//! - Encode as the canonical 36-character form,
//!   `xxxxxxxx-xxxx-7xxx-yxxx-xxxxxxxxxxxx`, in lowercase, and as 16
//!   big-endian bytes (the UUID binary form).
//!
//! Does NOT:
//!
//! - Generate ids, read clocks or draw randomness (see RandomGenerator).
//! - Handle other UUID versions, braces, `urn:uuid:` prefixes or the
//!   32-digit form without hyphens.

const std = @import("std");
const errors = @import("../errors.zig");
const Epoch = @import("../epoch.zig").Epoch;

/// Configuration for `UuidV7`. The layout is fixed by RFC 9562, so only
/// the type's identity and display name are configurable.
pub const UuidConfig = struct {
    /// Makes ids with otherwise identical configs distinct types.
    tag: type,
    /// What `{f}` calls the id. Display only.
    name: []const u8 = "UuidV7",
};

/// Bit positions in the u128, counted from the least significant bit.
const timestamp_shift = 80;
const version_shift = 76;
const rand_a_shift = 64;
const variant_shift = 62;

const version: u128 = 0x7;
const variant: u128 = 0b10;
const rand_b_mask: u128 = (1 << 62) - 1;

/// Lowercase hex digit -> value, or `invalid_digit`. Uppercase is
/// invalid here: `parse` is strict, `parseIgnoreCase` lowers first.
const invalid_digit: u8 = 0xFF;
const hex_value: [256]u8 = blk: {
    var table: [256]u8 = @splat(invalid_digit);
    for ("0123456789abcdef", 0..) |c, v| table[c] = v;
    break :blk table;
};

/// Which hex digit (0..31) string position `i` holds; `i` is not a hyphen.
fn nibbleIndex(comptime i: usize) u7 {
    var hyphens_before: usize = 0;
    for (is_hyphen[0..i]) |h| {
        if (h) hyphens_before += 1;
    }
    return i - hyphens_before;
}

/// Where the hyphens go in the canonical string, as a lookup table.
const is_hyphen: [36]bool = blk: {
    var table: [36]bool = @splat(false);
    for ([_]usize{ 8, 13, 18, 23 }) |i| table[i] = true;
    break :blk table;
};

/// A UUIDv7 id type. Each distinct `tag` gives a distinct type, so a
/// `SessionId` and a `RequestId` can't be mixed up.
pub fn UuidV7(comptime config: UuidConfig) type {
    return enum(u128) {
        /// Always a value `fromParts` could produce: version 7 and the
        /// RFC 9562 variant. Every constructor upholds this.
        _,

        const Self = @This();

        pub const Timestamp = u48;
        /// rand_a (12 bits) above rand_b (62 bits).
        pub const Random = u74;
        pub const Parts = struct {
            timestamp: Timestamp,
            random: Random,
        };

        pub const Layout = struct {
            pub const timestamp_bits = 48;
            pub const random_bits = 74;
            pub const total_bits: u8 = 128;
            /// Every bit of the u128 is used. Unlike a `RandomOrderedId`,
            /// that doesn't make every value valid: the version and
            /// variant bits are fixed (see `fromRaw`).
            pub const used_mask: u128 = std.math.maxInt(u128);
        };

        /// UUIDv7 timestamps always count from the Unix epoch.
        pub const epoch: Epoch = .unix;
        /// The last Unix millisecond a UUIDv7 can represent (in the year 10889).
        pub const max_unix_millis: u64 = std.math.maxInt(Timestamp);

        comptime {
            std.debug.assert(@sizeOf(Self) == @sizeOf(u128));
        }

        pub fn fromParts(parts: Parts) Self {
            const random_bits: u128 = parts.random;
            const result: Self = @enumFromInt((@as(u128, parts.timestamp) << timestamp_shift) |
                (version << version_shift) |
                ((random_bits >> 62) << rand_a_shift) |
                (variant << variant_shift) |
                (random_bits & rand_b_mask));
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

        /// Accepts a raw value from outside, checking that it is a UUIDv7.
        pub fn fromRaw(raw_value: u128) errors.UuidRawError!Self {
            if ((raw_value >> version_shift) & 0xF != version) return error.NotVersion7;
            if ((raw_value >> variant_shift) & 0b11 != variant) return error.NotRfc9562Variant;
            return @enumFromInt(raw_value);
        }

        /// The 128-bit value, version and variant bits included.
        pub fn raw(self: Self) u128 {
            return @intFromEnum(self);
        }

        /// The UUID binary form: 16 bytes, most significant first.
        pub fn toBytes(self: Self) [16]u8 {
            var bytes: [16]u8 = undefined;
            std.mem.writeInt(u128, &bytes, self.raw(), .big);
            return bytes;
        }

        /// Accepts the 16-byte binary form, with the same checks as `fromRaw`.
        pub fn fromBytes(bytes: [16]u8) errors.UuidRawError!Self {
            return fromRaw(std.mem.readInt(u128, &bytes, .big));
        }

        /// The timestamp and random fields, without the version and variant bits.
        pub fn decode(self: Self) Parts {
            const value = self.raw();
            std.debug.assert((value >> version_shift) & 0xF == version);
            std.debug.assert((value >> variant_shift) & 0b11 == variant);
            const rand_a: u128 = (value >> rand_a_shift) & 0xFFF;
            return .{
                .timestamp = @truncate(value >> timestamp_shift),
                .random = @intCast((rand_a << 62) | (value & rand_b_mask)),
            };
        }

        /// Unix milliseconds, as stored (UUIDv7 has no other epoch).
        pub fn timestamp(self: Self) Timestamp {
            return self.decode().timestamp;
        }

        /// rand_a and rand_b as one 74-bit number.
        pub fn random(self: Self) Random {
            return self.decode().random;
        }

        /// When this id was created, in Unix milliseconds.
        pub fn unixMillis(self: Self) u64 {
            return self.timestamp();
        }

        /// The timestamp field for a Unix millisecond. `TimestampOverflow`
        /// after the year 10889; never `BeforeEpoch`, since the epoch is 0.
        pub fn timestampFromUnixMillis(unix_millis: u64) errors.TimestampError!Timestamp {
            return std.math.cast(Timestamp, unix_millis) orelse error.TimestampOverflow;
        }

        /// The Unix millisecond a timestamp field stands for: the same number.
        pub fn unixMillisFromTimestamp(at: Timestamp) u64 {
            return at;
        }

        /// Whether two ids are the same 128 bits.
        pub fn eql(self: Self, other: Self) bool {
            return self == other;
        }

        /// Orders ids by timestamp, then random bits. The version and
        /// variant bits are the same in every id, so this is also the
        /// order of the raw values, the bytes and the strings.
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

        /// Length of the canonical string: 36 characters.
        pub const encoded_len = 36;

        /// The canonical form, lowercase: `017f22e2-79b0-7cc3-98c4-dc0c0c07398f`.
        pub fn toString(self: Self) [encoded_len]u8 {
            const digits = "0123456789abcdef";
            var out: [encoded_len]u8 = undefined;
            // Unrolled, so every position's shift is known at compile time.
            inline for (0..encoded_len) |i| {
                if (comptime is_hyphen[i]) {
                    out[i] = '-';
                } else {
                    const shift: u7 = 124 - 4 * comptime nibbleIndex(i);
                    out[i] = digits[@intCast((self.raw() >> shift) & 0xF)];
                }
            }
            return out;
        }

        /// Decodes the canonical form exactly as `toString` writes it:
        /// lowercase only, so every id has one valid string. For input
        /// from other systems, which RFC 9562 allows in any case, use
        /// `parseIgnoreCase`.
        pub fn parse(s: []const u8) errors.UuidParseError!Self {
            if (s.len != encoded_len) return error.InvalidLength;
            var value: u128 = 0;
            inline for (0..encoded_len) |i| {
                const c = s[i];
                if (comptime is_hyphen[i]) {
                    if (c != '-') return error.InvalidCharacter;
                } else {
                    const digit = hex_value[c];
                    if (digit == invalid_digit) return error.InvalidCharacter;
                    value = (value << 4) | digit;
                }
            }
            return fromRaw(value);
        }

        /// Like `parse`, but accepts upper- and mixed-case hex digits, as
        /// RFC 9562 requires of UUID readers.
        pub fn parseIgnoreCase(s: []const u8) errors.UuidParseError!Self {
            if (s.len != encoded_len) return error.InvalidLength;
            var lower: [encoded_len]u8 = undefined;
            return parse(std.ascii.lowerString(&lower, s));
        }

        /// Writes the canonical string.
        pub fn writeString(self: Self, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            try writer.writeAll(&self.toString());
        }

        /// `{f}` with this prints the canonical string alone.
        pub fn fmtString(self: Self) std.fmt.Alt(Self, writeString) {
            return .{ .data = self };
        }

        /// `{f}`: the name, the canonical string and the decoded fields.
        pub fn format(self: Self, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            const parts = self.decode();
            try writer.print("{s}({s})[t={d},r=0x{x}]", .{ config.name, &self.toString(), parts.timestamp, parts.random });
        }
    };
}

const TestUuid = UuidV7(.{ .tag = struct {} });

test "RFC 9562 appendix A.6: the UUIDv7 example value" {
    // unix_ts_ms 0x017F22E279B0 (2022-02-22 19:22:22 UTC), rand_a 0xCC3,
    // rand_b 0x18C4DC0C0C07398F.
    const id = try TestUuid.parse("017f22e2-79b0-7cc3-98c4-dc0c0c07398f");
    try std.testing.expectEqual(0x017F22E279B0, id.timestamp());
    try std.testing.expectEqual(1_645_557_742_000, id.unixMillis());
    try std.testing.expectEqual((0xCC3 << 62) | 0x18C4DC0C0C07398F, id.random());
    try std.testing.expectEqual(0x017F22E279B07CC398C4DC0C0C07398F, id.raw());

    const built = TestUuid.fromParts(.{ .timestamp = 0x017F22E279B0, .random = (0xCC3 << 62) | 0x18C4DC0C0C07398F });
    try std.testing.expectEqualStrings("017f22e2-79b0-7cc3-98c4-dc0c0c07398f", &built.toString());
    try std.testing.expectEqualSlices(u8, &.{ 0x01, 0x7f, 0x22, 0xe2, 0x79, 0xb0, 0x7c, 0xc3, 0x98, 0xc4, 0xdc, 0x0c, 0x0c, 0x07, 0x39, 0x8f }, &built.toBytes());
}

test "every id carries version 7 and the RFC 9562 variant" {
    for ([_]TestUuid.Parts{
        .{ .timestamp = 0, .random = 0 },
        .{ .timestamp = std.math.maxInt(u48), .random = std.math.maxInt(u74) },
        .{ .timestamp = 12345, .random = 0x2AAAAAAAAAAAAAAAAAA },
    }) |parts| {
        const text = TestUuid.fromParts(parts).toString();
        try std.testing.expectEqual('7', text[14]);
        try std.testing.expect(std.mem.indexOfScalar(u8, "89ab", text[19]) != null);
    }
}

test "fromRaw, fromBytes and parse reject other versions and variants" {
    const valid: u128 = 0x017F22E279B07CC398C4DC0C0C07398F;
    try std.testing.expectError(error.NotVersion7, TestUuid.fromRaw(valid ^ (0x3 << 76))); // version 4
    try std.testing.expectError(error.NotRfc9562Variant, TestUuid.fromRaw(valid ^ (0b11 << 62))); // variant 01
    try std.testing.expectError(error.NotRfc9562Variant, TestUuid.fromRaw(valid | (0b11 << 62))); // variant 11
    try std.testing.expectError(error.NotVersion7, TestUuid.fromBytes(@splat(0))); // the nil UUID
    // A version 4 UUID, from RFC 9562 appendix A.3.
    try std.testing.expectError(error.NotVersion7, TestUuid.parse("919108f7-52d1-4320-9bac-f847db4148a8"));
}

test "parse is strict; parseIgnoreCase accepts any case" {
    const lower = "017f22e2-79b0-7cc3-98c4-dc0c0c07398f";
    const upper = "017F22E2-79B0-7CC3-98C4-DC0C0C07398F";
    try std.testing.expectError(error.InvalidCharacter, TestUuid.parse(upper));
    try std.testing.expectEqual(try TestUuid.parse(lower), try TestUuid.parseIgnoreCase(upper));
    try std.testing.expectEqual(try TestUuid.parse(lower), try TestUuid.parseIgnoreCase("017f22E2-79b0-7Cc3-98c4-dc0c0c07398F"));

    try std.testing.expectError(error.InvalidLength, TestUuid.parse("017f22e279b07cc398c4dc0c0c07398f"));
    try std.testing.expectError(error.InvalidLength, TestUuid.parseIgnoreCase("{017f22e2-79b0-7cc3-98c4-dc0c0c07398f}"));
    try std.testing.expectError(error.InvalidCharacter, TestUuid.parse("017f22e2_79b0-7cc3-98c4-dc0c0c07398f"));
    try std.testing.expectError(error.InvalidCharacter, TestUuid.parse("017f22e2-79b0-7cc3-98c4-dc0c0c07398g"));
    try std.testing.expectError(error.InvalidCharacter, TestUuid.parse("017f22e2-79b-07cc3-98c4-dc0c0c07398f"));
}

test "bytes round trip" {
    const id = TestUuid.fromParts(.{ .timestamp = 1_735_689_600_000, .random = 42 });
    try std.testing.expectEqual(id, try TestUuid.fromBytes(id.toBytes()));
}

test "format uses the name and the canonical string" {
    const Named = UuidV7(.{ .tag = struct {}, .name = "SessionId" });
    var buf: [128]u8 = undefined;
    const text = try std.fmt.bufPrint(&buf, "{f}", .{try Named.parse("017f22e2-79b0-7cc3-98c4-dc0c0c07398f")});
    try std.testing.expectEqualStrings("SessionId(017f22e2-79b0-7cc3-98c4-dc0c0c07398f)[t=1645557742000,r=0x330d8c4dc0c0c07398f]", text);
}
