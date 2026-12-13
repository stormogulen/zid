# zid — Ordered Identity in Zig

A small, strongly typed, compile-time verified ordered identity primitive: no allocation, no mutexes in the generators.

[![CI](https://github.com/stormogulen/zid/actions/workflows/main.yml/badge.svg)](https://github.com/stormogulen/zid/actions/workflows/main.yml)

[![Zig](https://img.shields.io/badge/zig-0.16.0%20%7C%200.17.1-orange)](https://ziglang.org/)


## Install

```sh
zig fetch --save git+https://github.com/stormogulen/zid#v0.3.0
```

<!-- zig-snippet: unchecked -->
```zig
// build.zig
const zid = b.dependency("zid", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zid", zid.module("zid"));
```

Works with Zig 0.16.0 and 0.17.1; CI tests both.

## Features

- **Type-level configuration** — Bit layout defined at type creation
- **Compile-time verified** — Invalid configs fail at compile time
- **No allocation, no mutexes** — The generators allocate nothing and take no mutexes of their own; all bit packing/unpacking is inlined
- **Explicit errors** — Clock drift, sequence exhaustion surfaced to caller
- **Testable** — Swappable clock implementations for deterministic tests
- **Standard formats** — ULIDs and UUIDv7 (RFC 9562), as strings and bytes

## Design Constraints

- **`Generator` is single-threaded** — it is not safe to share across
  threads; no locking is used, which is part of how it avoids mutex overhead.
  Give each thread its own `Generator` and node id (see
  `examples/threaded`), or share one node with `AtomicGenerator` (see
  [Sharing a generator across threads](#sharing-a-generator-across-threads)).
- **One check is always on** — zid's rule: an invariant whose failure
  would hand you a wrong id is a real check (`@panic`) that stays in
  every build mode, because zid doesn't choose your build mode and a
  failed `std.debug.assert` is undefined behaviour in ReleaseFast. Only
  one invariant qualifies, "ids strictly increase", and it costs one
  branch per id. The other assertions check things the field types
  already guarantee (zid's own bit packing), so they use
  `std.debug.assert` and cost nothing in ReleaseFast.
- **Node id assignment is out of scope** — node ids are typed to the
  configured width (`UserId.Node` is a `u10` for 10 node bits), so an
  out-of-range node can't be passed in. Converting a runtime integer is
  the caller's boundary: `std.math.cast(UserId.Node, value)`. Assigning
  unique ids across a fleet is left to the caller. Two live generators
  with the same node id will issue duplicate ids, and zid cannot detect
  it.

## Extending zid

OrderedId is the reference implementation, not the only one. Anything
that follows the same shape counts as part of the zid ecosystem:

- **Strongly typed** — each config is its own type, not a raw u64.
- **Comptime config** — bad configs fail to compile, not to run.
- **Explicit errors** — failures come back as real Zig errors, never
  a magic value or a panic.
- **Swappable dependencies** — anything that isn't deterministic (a
  clock, randomness, a C library) gets passed in, so it can be swapped
  for a fake in tests.

`src/ordered/` is the reference to copy from.

A couple of things worth knowing if you're adding a new identifier type:

- **Unordered ids** (hash-based ids, and UUID versions that aren't
  lexicographically time-ordered, such as v4) don't sort the way
  `OrderedId` does — that's fine, just say so in the doc comment.
  (`UuidV7` and v6 do: `UuidV7` sorts by timestamp first, and ids from
  one generator strictly increase even within a millisecond.)
- **Wrapping a C library** is a different deal than pure Zig bit
  math — the FFI calls aren't free, C error codes should become real
  Zig errors, and it should be clear who owns any memory. Still
  welcome, just don't call it zero-cost.

## Examples & Tests

```sh
zig build test              # unit, property and fuzz-corpus tests, plus every README example
zig build examples           # compile every example without running it
zig build run                # basic Generator + decode walkthrough
zig build run-type-safety    # compile-time type distinctness, eql correctness
zig build run-testing        # deterministic testing with ManualClock
zig build run-threaded       # one Generator and node id per thread
zig build run-shared-generator  # several threads sharing one AtomicGenerator
zig build run-random         # RandomOrderedId: ids that need no node id
zig build run-random-testing # deterministic RandomOrderedId tests with a seeded PRNG
zig build run-random-threaded  # one RandomGenerator per thread, no node ids
zig build run-standards      # ULIDs and UUIDv7s, and parsing ids from other systems
zig build run-benchmark -Doptimize=ReleaseFast  # generator cost vs real-clock throughput
```

The Zig examples in this README are compiled and run by `readme_test.zig`,
which also fails if a README block and its compiled version drift apart.

## Quick Start
<!-- zig-snippet: quick-start -->
```zig
const UserId = zid.OrderedId(.{
    .timestamp_bits = 41,
    .node_bits = 10,
    .sequence_bits = 12,
    .tag = struct {},
    .epoch = .fromUnixMillis(1_735_689_600_000), // 2025-01-01T00:00:00Z
});

pub fn main(init: std.process.Init) !void {
    var clock = zid.MonotonicClock.init(init.io);

    var gen = zid.Generator(UserId, zid.MonotonicClock).init(.{
        .clock = &clock,
        .node = 1,
    });

    const id = try gen.next();
    _ = id;
}
```

### Clocks

- `MonotonicClock` (recommended): reads the wall clock once at init,
  then adds monotonic time. An NTP step or a manual change of the
  system time can't make ids go backwards within the process.
- `SystemClock`: reads the wall clock on every call, so it follows
  every change to the system time. If it steps backwards, `next()`
  returns `error.ClockMovedBackwards` until real time catches up.
- `ManualClock`: set by hand, for deterministic tests.
- Your own: any struct with `pub fn now(self: *Self) zid.UnixMillis`.
  Build the reading with `.{ .millis = ... }` or
  `zid.UnixMillis.fromNanoseconds(...)`, so the unit is stated where the
  reading is made; a clock that returns a bare integer doesn't compile.

### Resuming after a restart

Monotonicity and uniqueness only hold within one generator. A freshly
started process makes no promise about ids the previous run issued, and
`init` after a restart can repeat them:

- Two runs can issue ids in the same millisecond.
- A new `MonotonicClock` re-anchors to the wall clock. If the old
  process's clock had drifted ahead of the wall clock (it runs on
  monotonic time and the two clocks tick at slightly different rates,
  so the gap grows with uptime), the new one can start *behind* ids the
  old one already issued.
- With `SystemClock`, the system time may simply have been set back.

With the same node id, any of these can produce an id that already
exists. To rule it out, store the last issued id and resume from it:

<!-- zig-snippet: resume-save -->
```zig
// While running, or on shutdown: keep the last id.
if (gen.lastIssued()) |last| try store.save(&last.toString());
```

On start, parse it back and resume after it:

<!-- zig-snippet: resume-start -->
```zig
const last = try UserId.parse(try store.load());
var gen = try zid.Generator(UserId, zid.MonotonicClock).initAfter(.{
    .clock = &clock,
    .node = 1,
}, last); // error.NodeMismatch if it came from another node
```

Every new id is greater than `last`. If the clock is behind it, `next()`
reports `error.ClockMovedBackwards` rather than issuing a duplicate, so
the caller can wait or fail loudly. `AtomicGenerator` has the same
`lastIssued` and `initAfter`.

`initAfter` alone is not crash-safe: a process that crashes can only
resume from the last id it managed to save, and ids issued after that
save can be issued again. For a strict guarantee, either give each run
its own node id or reserve time ahead: save a timestamp a little in the
future *before* handing out any id up to it, and resume after it with
`initAfterTimestamp`:

<!-- zig-snippet: reserve-start -->
```zig
const block_ms = 1_000;

// On start: skip everything up to the previous run's reservation.
const reserved = try store.loadTimestamp();
var gen = zid.Generator(UserId, zid.MonotonicClock).initAfterTimestamp(.{
    .clock = &clock,
    .node = 1,
}, reserved);
var reserved_until = reserved;

// The clock is normally a little behind the reservation after a restart:
// wait that out. Further behind than a block means the clock was set
// back, so fail loudly instead of spinning.
const reserved_unix = UserId.unixMillisFromTimestamp(reserved);
if (reserved_unix -| clock.now().millis > block_ms) return error.ClockMovedBackwards;
const spin: zid.SpinWait = .{};
while (clock.now().millis <= reserved_unix) spin.wait();
```

Then, for every id:

<!-- zig-snippet: reserve-each -->
```zig
const id = try gen.nextRetrying(zid.SpinWait{});
if (id.timestamp() > reserved_until) {
    reserved_until = id.timestamp() +| block_ms;
    try store.saveTimestamp(reserved_until); // Saved before the id leaves.
}
```

Until the clock passes `reserved`, `next()` reports
`error.ClockMovedBackwards` (or `error.SequenceExhausted` at that exact
millisecond). `nextRetrying` only waits out the second, which is why the
snippet waits for the clock first. The trade-off: a restart can wait up
to `block_ms`, and the store is written about once per block instead of
once per id. `AtomicGenerator` has
`initAfterTimestamp` too.

The same clock differences make ids from *different* nodes only roughly
chronological: each node's clock is anchored separately, so ids from two
nodes can sort a few milliseconds off their true creation order. Within
one node the order is exact.

### Bit layout

`OrderedId` packs three fields into one `u64`, most significant first.
With the 41/10/12 layout from the Quick Start:

```
 63  62                      22 21        12 11            0
+---+--------------------------+------------+---------------+
| 0 |   timestamp (41 bits)    | node (10)  | sequence (12) |
+---+--------------------------+------------+---------------+
```

- **timestamp** counts milliseconds since the id type's epoch.
- **node** says which generator issued the id.
- **sequence** counts ids issued in the same millisecond (4096 per
  millisecond per node here).

Ids compare as plain integers, so sorting by `raw()` sorts by time,
then node, then sequence. Any bits above the three fields are always
zero.

### Lifetime

A layout with `timestamp_bits` bits runs out after `2^timestamp_bits`
milliseconds from its epoch (41 bits is about 69.7 years). After that,
`next()` returns `error.TimestampOverflow`. `max_unix_millis` says
exactly when:

<!-- zig-snippet: lifetime -->
```zig
const expires_at_ms = UserId.max_unix_millis; // last representable Unix ms
```

With the 2025-01-01 epoch used throughout this README and 41 bits, that
is in 2094. With `.unix` it would be 2039-09-07, which is why the epoch
has no default.

### Waiting out sequence exhaustion

When all sequence values for the current millisecond are used,
`next()` returns `error.SequenceExhausted` and leaves the choice to the
caller. `nextRetrying` is the common choice: it calls your waiter and
tries again until the clock moves on.

<!-- zig-snippet: retrying -->
```zig
const id = try gen.nextRetrying(zid.SpinWait{});
```

A waiter is anything with a `wait(self)` method, so a program with an
event loop can sleep instead of spinning. Every error other than
`SequenceExhausted` is returned as is.

Normally the wait is shorter than a millisecond, so `zid.SpinWait` is a
good fit. With a clock skew tolerance (see below) it can last as long as
the tolerance, and a sleeping waiter is the better choice.

### Tolerating small clock steps

With `SystemClock`, an NTP correction can move time back a few
milliseconds. By default that makes `next()` return
`error.ClockMovedBackwards`. To absorb steps up to a limit instead:

<!-- zig-snippet: skew -->
```zig
var gen = zid.Generator(UserId, zid.SystemClock).init(.{
    .clock = &clock,
    .node = 1,
    .clock_skew_tolerance_ms = 5,
});
```

Within the tolerance the generator keeps issuing ids at the last
timestamp, so ids stay strictly increasing but run slightly ahead of
the wall clock, and the sequence can run out sooner. A step larger than
the tolerance is still an error. If the sequence runs out while the
clock is still behind, `next()` returns `error.SequenceExhausted` until
the clock catches up, which can take up to the tolerance; `nextRetrying`
with `zid.SpinWait` busy-waits for that long. `MonotonicClock` never
steps back, so it doesn't need this.

### Sharing a generator across threads

`AtomicGenerator` has the same API as `Generator`, but `next()` can be
called from any thread on one shared generator:

<!-- zig-snippet: atomic -->
```zig
var gen = zid.AtomicGenerator(UserId, zid.MonotonicClock).init(.{
    .clock = &clock,
    .node = 1,
});
// from any thread:
const id = try gen.nextRetrying(zid.SpinWait{});
```

Its whole state is the last id, advanced with a compare-and-swap, so
there is no lock in the generator itself. Things to know:

- It needs a target where Zig allows 64-bit atomics. With Zig 0.16.0 it
  does not compile for `x86-linux` or `arm-linux-gnueabihf`, whatever
  CPU model was tried (baseline, `pentium`, `i686`, `pentium4`,
  `cortex_a7`), so use `Generator` on 32-bit targets: there,
  `AtomicGenerator` is a compile error saying so, and
  `zid.atomic_generator_supported` lets code that builds for both
  pick one at compile time. CI runs the tests on `x86-linux` and
  compiles them for `aarch64-linux`, `riscv64-linux` and
  `arm-linux-gnueabihf` (`zig build check -Dtarget=...`). Lock-freedom
  also assumes the clock's `now` doesn't block.
- Ids are ordered by allocation, meaning the order in which the
  compare-and-swap succeeded. That is not necessarily the order in which
  `next()` calls return across threads: a thread can win the swap, be
  descheduled, and return after another thread has returned a later id.
- It is slower than `Generator` even without contention, because of the
  atomic operation. Run `zig build run-benchmark -Doptimize=ReleaseFast`
  to measure it on your machine. If each thread can have its own node
  id, a `Generator` per thread is faster.
- The clock's `now` is called from several threads at once, so it must
  be safe for that. `MonotonicClock` and `SystemClock` are; `ManualClock`
  is not.
- It needs a layout with at least one unused bit (the layout must use
  fewer than 64 bits). A full 64-bit layout is a compile error.

### Ordering and range queries

Ids order by timestamp, then node, then sequence:

<!-- zig-snippet: ordering -->
```zig
std.mem.sort(UserId, ids, {}, UserId.lessThan);
if (a.order(b) == .lt) {
    // a sorts first: an earlier millisecond, or the same one and a
    // lower node, or the same node and a lower sequence.
}
```

`minAt` and `maxAt` give the smallest and largest id any node can
produce in a millisecond, which turns a time range into an id range:

<!-- zig-snippet: range -->
```zig
const from = UserId.minAt(try UserId.timestampFromUnixMillis(start_ms));
const to = UserId.maxAt(try UserId.timestampFromUnixMillis(end_ms));
// WHERE id BETWEEN from.raw() AND to.raw()
```

No generator is needed for this: the conversions live on the id type.

### Building ids from integers

`fromParts` takes typed fields, so an out-of-range literal is a compile
error. For values that arrive at runtime, `fromInts` checks each one:

<!-- zig-snippet: from-ints -->
```zig
const id = try UserId.fromInts(timestamp, node, sequence); // zid.FieldError
```

### Epochs

The epoch is part of the id type, and every config must set one: it
decides when the id type runs out, so it shouldn't be a default nobody
chose. A recent epoch makes the timestamp bits last longer (41 bits last
about 69 years). `.unix` is there for tests and for formats that really
count from 1970:

<!-- zig-snippet: epoch -->
```zig
const UserId = zid.OrderedId(.{
    .timestamp_bits = 41,
    .node_bits = 10,
    .sequence_bits = 12,
    .tag = struct {},
    .epoch = .fromUnixMillis(1_735_689_600_000), // 2025-01-01T00:00:00Z
});

const created_at = id.unixMillis();
```

Ids with different epochs are different types, so they can't be mixed
by accident. An epoch so late that the largest timestamp would overflow
u64 Unix milliseconds is a compile error.

### Printing ids

`toString()` returns the 13-character encoded id as a `[13]u8`. To print
it without an intermediate buffer, use `fmtString()` with `{f}`, or
`writeString` on any `std.Io.Writer`:

<!-- zig-snippet: printing -->
```zig
std.log.info("created {f}", .{id.fmtString()}); // created 0DKQ1Z3T5W7A9
try id.writeString(writer);
```

Plain `{f}` on the id itself prints the debug form with the decoded
fields, `OrderedId(<raw>)[t=..,n=..,s=..]`, which is better for logs you
read than for strings you parse. Set `.name` in the config (for example
`.name = "UserId"`) and it prints `UserId(<raw>)[...]` instead, so a log
line says which id type it shows. The name is only for display; it isn't
part of the encoded string.

Decoding is strict on purpose: `parse` accepts only the 32 uppercase
alphabet characters, exactly 13 of them. Lowercase letters and
look-alikes such as `O` or `l` are rejected rather than guessed at, so
every id has exactly one valid spelling, and two strings name the same
id only if they are equal. That is stricter than Crockford's Base32,
whose alphabet zid uses: his decoding rules also accept lowercase and
read `I` and `L` as `1` and `O` as `0`. zid keeps the alphabet and
leaves those rules out; normalize user-typed input yourself before
`parse` if you want them.

### Boundaries

Ids coming from outside (a database column, a URL) go through a
checked boundary, which rejects anything this layout couldn't have
produced:

<!-- zig-snippet: boundaries -->
```zig
const from_db = try UserId.fromRaw(raw_value); // error.ReservedBitsSet
const from_url = try UserId.parse(text); // zid.DecodeError or error.ReservedBitsSet
```

Each fallible call returns only the errors it can actually produce
(`zid.NextError`, `zid.TimestampError`, `zid.ResumeError`,
`zid.RawError`, `zid.ParseError`, `zid.FieldError`), so callers can
`switch` over them exhaustively.

### Making sure a config is checked

Zig only analyses declarations that something uses. A config that is
declared but never referenced -- or only referenced from a function nobody
calls yet -- is never checked, so an invalid one compiles silently until
the day it's first used. One line next to the declaration forces the
check:

<!-- zig-snippet: checked-config -->
```zig
const UserId = zid.OrderedId(.{
    .timestamp_bits = 41,
    .node_bits = 10,
    .sequence_bits = 12,
    .tag = struct {},
    .epoch = .fromUnixMillis(1_735_689_600_000), // 2025-01-01T00:00:00Z
});
// An invalid config is a compile error from day one:
comptime {
    _ = UserId;
}
```

## Ids without node ids

`OrderedId` needs a unique node id per generator, and two generators that
share one silently issue duplicates. `RandomOrderedId` needs none: it is
TigerBeetle's recommended layout (and a ULID's), a timestamp in the high
bits and random bits below it, in one `u128`.

<!-- zig-snippet: random-id -->
```zig
const OrderKey = zid.RandomOrderedId(.{
    .timestamp_bits = 48, // like TigerBeetle and ULID
    .random_bits = 80,
    .tag = struct {},
    .epoch = .fromUnixMillis(1_735_689_600_000), // 2025-01-01T00:00:00Z
});
```

The generator takes its randomness the way it takes its clock: passed
in. `zid.IoRandom` is the operating system's, through `std.Io`:

<!-- zig-snippet: random-generator -->
```zig
var clock = zid.MonotonicClock.init(io);
var random = zid.IoRandom.init(io);
var gen = zid.RandomGenerator(OrderKey, zid.MonotonicClock, zid.IoRandom).init(.{
    .clock = &clock,
    .random = &random,
});

const key = try gen.next();
const text = key.toString(); // 26 characters
```

In tests a seeded PRNG makes every id predictable:

<!-- zig-snippet: random-testing -->
```zig
var manual = zid.ManualClock{ .value = OrderKey.epoch.unix_millis + 1_000 };
var prng: std.Random.DefaultPrng = .init(42); // same seed, same ids
var gen = zid.RandomGenerator(OrderKey, zid.ManualClock, std.Random.DefaultPrng).init(.{
    .clock = &manual,
    .random = &prng,
});
```

How it works, and where it differs from TigerBeetle:

- **A new millisecond** starts from fresh random bits, drawn with the top
  bit clear, so at least half the field is left to count through. With
  80 bits, running out (`error.SequenceExhausted`) takes 2^79 ids in one
  millisecond. TigerBeetle moves the timestamp forward instead; zid
  reports it, as `OrderedId` does.
- **Within a millisecond** it adds one to the last id's random bits, so
  one generator's ids strictly increase.
- **A clock that steps back** is `error.ClockMovedBackwards`, with the
  same `clock_skew_tolerance_ms` as `Generator`. TigerBeetle absorbs every
  step back; set the tolerance to `std.math.maxInt(u64)` for that.
- **Collisions** need two generators whose counting ranges overlap in the
  same millisecond. For two generators issuing n ids each in one
  millisecond the chance is about 2n / 2^79: negligible, though slightly
  higher than for fully random ids, which is the price of ordering.
- **Threads:** there is no atomic version. Give each thread its own
  generator; without node ids there is nothing to hand out.
- **Strings** are 26 characters, strict like `OrderedId`'s. With the
  `.ulid` config they are ULIDs; see below.

Which to use: `OrderedId` when you can assign node ids. It is half the
size (a `u64`), fully deterministic, and orders ties by node.
`RandomOrderedId` when assigning node ids is a nuisance: many short-lived
processes, ids made on clients, devices that come and go.

## Standard formats: ULID and UUIDv7

When ids leave your program, a standard format saves everyone a
converter. zid has two, both time-ordered and both made by
`RandomGenerator`.

A **ULID** is a `RandomOrderedId` with the `.ulid` config: a 48-bit Unix
millisecond timestamp and 80 random bits.

<!-- zig-snippet: ulid -->
```zig
const EventKey = zid.RandomOrderedId(.ulid(struct {}));

// The ULID spec says readers accept any case; `parse` alone is strict.
const key = try EventKey.parseIgnoreCase("01arz3ndektsv4rrffq69g5fav");
const text = key.toString(); // "01ARZ3NDEKTSV4RRFFQ69G5FAV"
const bytes = key.toBytes(); // the ULID binary form, 16 bytes
```

A **UUIDv7** (RFC 9562) has the same 48-bit timestamp, then the version
and variant bits every UUID carries, around 74 random bits. It is what
databases and other languages already understand as a `uuid`.

<!-- zig-snippet: uuid-type -->
```zig
const SessionId = zid.UuidV7(.{ .tag = struct {} });
```

<!-- zig-snippet: uuid-generator -->
```zig
var gen = zid.RandomGenerator(SessionId, zid.MonotonicClock, zid.IoRandom).init(.{
    .clock = &clock,
    .random = &random,
});

const id = try gen.next();
const text_form = id.toString(); // "01a1fea2-1313-7534-9e5f-2a748697e460", say
```

<!-- zig-snippet: uuid-parse -->
```zig
const id = try SessionId.parseIgnoreCase("017F22E2-79B0-7CC3-98C4-DC0C0C07398F");
const created = id.unixMillis(); // 1_645_557_742_000
const column = id.toBytes(); // for a 16-byte uuid column
```

- **Strict and lenient parsing.** `parse` accepts exactly what
  `toString` writes (uppercase for ULIDs, lowercase for UUIDs), so every
  id has one string. Both standards ask readers to accept any case;
  `parseIgnoreCase` does. Neither accepts anything else: no Crockford
  `I`/`L`/`O` aliases, no braces, `urn:uuid:` or hyphen-less UUIDs.
- **Checked on the way in.** `UuidV7.fromRaw`, `fromBytes` and `parse`
  reject other UUID versions (`error.NotVersion7`) and variants
  (`error.NotRfc9562Variant`). A ULID can't be invalid except for a
  first character above `7` (`error.ValueTooLarge`).
- **Generation** is RFC 9562's "monotonic random" method (section 6.2,
  method 2): fresh random bits on a new millisecond, plus one within it.
  Ids from one generator strictly increase, and the string, byte and
  integer orders all agree.
- **Collisions** work as for `RandomOrderedId`, with fewer random bits:
  for two generators issuing n ids each in the same millisecond, about
  2n / 2^79 for a ULID and 2n / 2^73 for a UUIDv7. Both negligible.
- **Tested against the standards:** the RFC 9562 UUIDv7 example
  (appendix A.6), and the ULID spec's examples, monotonic sequence and
  largest value.
- **Same API** as `RandomOrderedId`: `fromParts`, `fromInts`, `minAt` and
  `maxAt` for range queries, `{f}` printing, typed ids through `.tag`.

Which to use: UUIDv7 when the id goes into a database `uuid` column or
another system that expects UUIDs. ULID when you want the shorter,
case-insensitive string, or the other side speaks ULID.

## License

MIT, see [LICENSE](LICENSE). Changes are listed in [CHANGELOG.md](CHANGELOG.md).
