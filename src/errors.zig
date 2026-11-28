//! Error sets.
//!
//! Each fallible operation gets its own, minimal error set, so callers
//! can switch over exactly the failures that operation can produce.

const encoding = @import("encoding.zig");

/// Converting Unix milliseconds to an id's timestamp
/// (`OrderedId.timestampFromUnixMillis`, and as part of `Generator.next`).
pub const TimestampError = error{
    /// The time is earlier than the id type's epoch.
    BeforeEpoch,
    /// The epoch-relative timestamp doesn't fit the layout's timestamp
    /// field.
    TimestampOverflow,
};

/// `Generator.next`.
pub const NextError = TimestampError || error{
    /// The clock reads earlier than the previous id's timestamp.
    ClockMovedBackwards,
    /// Every sequence value for the current millisecond is used up.
    SequenceExhausted,
};

/// `OrderedId.fromInts`: a runtime integer that doesn't fit its field.
pub const FieldError = error{
    TimestampOutOfRange,
    NodeOutOfRange,
    SequenceOutOfRange,
};

/// `RandomOrderedId.fromInts`: a runtime integer that doesn't fit its field.
pub const RandomFieldError = error{
    TimestampOutOfRange,
    RandomOutOfRange,
};

/// `Generator.initAfter`.
pub const ResumeError = error{
    /// The id to resume after was issued for a different node.
    NodeMismatch,
};

/// `OrderedId.fromRaw`.
pub const RawError = error{
    /// The value has bits set outside the layout's fields, so it could
    /// not have been produced by `fromParts` or a `Generator`.
    ReservedBitsSet,
};

/// `OrderedId.parse`.
pub const ParseError = encoding.DecodeError || RawError;

/// `UuidV7.fromRaw` and `UuidV7.fromBytes`: a value that isn't a UUIDv7.
pub const UuidRawError = error{
    /// The version field (bits 48-51 of the UUID) is not 7.
    NotVersion7,
    /// The variant field (bits 64-65) is not `10`, the variant RFC 9562
    /// defines; the value comes from some other UUID family.
    NotRfc9562Variant,
};

/// `UuidV7.parse` and `UuidV7.parseIgnoreCase`.
pub const UuidParseError = error{
    /// Not exactly 36 characters.
    InvalidLength,
    /// A hyphen missing from its place, or anything but a hex digit
    /// elsewhere (uppercase counts, for `parse`).
    InvalidCharacter,
} || UuidRawError;
