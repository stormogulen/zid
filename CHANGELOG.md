# Changelog

## Version 0.4.0

### Changed

- Builds and passes its tests on Zig 0.17.1 as well as 0.16.0, and CI
  tests both. No API change. The clock, random-source and waiter
  signature checks now compare whole function types (`@typeInfo` changed
  shape in 0.17), so a wrong `now`, `fill` or `wait` reports the type it
  found.

- `checkWaiter` now validates the full `wait` signature at compile time
  (exactly one concrete `self` parameter, a receiver the waiter form can
  actually call, and a `void` return). A `wait` with a generic
  (`anytype`) self is rejected too, since it can't be validated at the
  contract boundary. Waiters that only had a declaration named `wait`
  and relied on the call site to reject them now fail in `checkWaiter`
  with a message naming the contract instead.

### Documentation

- `AtomicGenerator`: documented next to its state fields that only
  `state` is mutated after init (by the compare-and-swap), that the plain
  fields depend on the publication edge established by whoever shares the
  generator (thread spawn, a synchronized channel), and that the internal
  atomics do not make unsynchronized publication safe.
- Documented that a clock reading before the id type's epoch is always
  `error.BeforeEpoch`, regardless of `clock_skew_tolerance_ms`.
- Documented that `RandomGenerator.next` keeps its draw before the clock
  read, so failed calls and retries still consume randomness.
- Replaced the unqualified "zero-cost" tagline with what is actually
  guaranteed: no allocation and no mutexes in the generators (README and
  examples).
- Fixed the "Extending zid" note that said UUIDs don't sort the way
  `OrderedId` does: `UuidV7` (and v6) are lexicographically
  time-ordered, so the note now covers unordered ids (hash-based ids,
  and UUID versions that aren't time-ordered, such as v4) and states
  `UuidV7`'s per-generator ordering within a millisecond.

## Version 0.3.0

### Added
- `UuidV7(.{ .tag = ... })`: UUID version 7 (RFC 9562) ids. A 48-bit Unix
  millisecond timestamp and 74 random bits around the version and
  variant bits, with the same API as `RandomOrderedId`. Canonical
  36-character strings (`parse` strict lowercase, `parseIgnoreCase` any
  case), 16-byte big-endian `toBytes`/`fromBytes`, and `fromRaw` checks
  that rejects other versions (`error.NotVersion7`) and variants
  (`error.NotRfc9562Variant`). New error sets `UuidRawError` and
  `UuidParseError`.
- `RandomGenerator` makes `UuidV7` ids, using RFC 9562's "monotonic
  random" method. `UuidV7` joins the random property and fuzz tests.
- `RandomConfig.ulid(tag)`: the ULID layout as a preset,
  `zid.RandomOrderedId(.ulid(struct {}))`.
- `RandomOrderedId.toBytes`/`fromBytes` (16 big-endian bytes; the ULID
  binary form for `.ulid`) and `parseIgnoreCase` (lowercase accepted,
  as the ULID spec requires of readers).
- Tests against the standards: the RFC 9562 UUIDv7 example, and the
  ULID spec's examples, monotonic sequence and largest value.
- `examples/standards` (`zig build run-standards`, run in CI) and a
  README section on both formats.
- Fuzz and property tests for the new inputs: `parse`, `parseIgnoreCase`,
  `fromBytes` and `fromRaw` on every random layout and UuidV7, checked
  against a reference written from the formats' definitions.
- The benchmark measures UuidV7 generation and the ULID and UUIDv7
  string round trips (about 7 and 10 ns on x86-64).

### Changed
- `RandomGenerator` checks its id type's full contract at compile time
  (`Timestamp`, `Random`, `Parts`, and the signatures of `fromParts`,
  `timestampFromUnixMillis`, `maxAt`, `timestamp`, `random` and `raw`),
  so a type that doesn't fit gets one error naming what is missing.

### Documentation
- Doc comments on every public `RandomOrderedId` and `UuidV7`
  declaration.
- The README gives the collision odds for both formats.

## Version 0.2.0

### Added
- `RandomOrderedId`: time-ordered ids that need no node id, in one `u128`:
  a timestamp and random bits (TigerBeetle's recommended layout, and a
  ULID's). Typed config with a required epoch, like `OrderedId`.
- `RandomGenerator(Id, Clock, Random)`: single-threaded generator. Fresh
  random bits (top bit clear) on a new millisecond, plus one within a
  millisecond; clock steps back and exhaustion are errors, with the same
  skew tolerance as `Generator`. One random draw per call, so a seeded
  PRNG makes every id predictable.
- `zid.IoRandom`: the operating system's randomness through `std.Io`.
  Any type with `fill(self, []u8)` works, including
  `std.Random.DefaultPrng`.
- `encoding.Codec(T)`: the Base32 encoding for any unsigned integer type;
  `u128` ids are 26 characters, the same as a ULID.
- An independent reference model, a property test and a fuzz target for
  `RandomGenerator`.
- Examples: `examples/random` (`zig build run-random`),
  `examples/random_testing` (deterministic tests with a seeded PRNG) and
  `examples/random_threaded` (one generator per thread, no node ids);
  the benchmark measures `RandomGenerator` with a PRNG and with
  `IoRandom`.
- Nothing about `OrderedId`, its generators or its string form changes.

### Fixed
- The tiny-random-field test and `examples/random_testing` expected 2 or
  3 ids in a millisecond for a 2-bit random field; it is 3 or 4, since
  the starting value is itself the first id's random bits. A new test
  drives `successor` with both possible starts.

### Changed
- `MonotonicClock.init` reads the wall clock between two monotonic
  readings and anchors to the middle of the gap, computed in nanoseconds
  so the correction isn't lost to millisecond rounding. It retries up to
  8 times for a gap under 1 ms, otherwise keeps the tightest attempt.
  The anchor math is a pure helper with its own tests.

### Documentation and CI
- One owner per generator: all three generators document that copying
  one after it has issued ids forks its state and can repeat ids, and
  that threads share an `AtomicGenerator` by pointer.
  `Generator.initAfter` notes that it relies on no other generator
  using the node meanwhile.
- `MonotonicClock` documents that initialization is best-effort and
  states the bound: within half the sampling gap, plus under 1 ms from
  rounding.
- `RandomOrderedId` and its examples describe uniqueness across
  generators as probabilistic (overwhelmingly likely), not guaranteed.
- CI runs the three random examples (`run-random`, `run-random-testing`,
  `run-random-threaded`), not only compiles them.

## Version 0.1.0

### Documentation and CI
- Both generators are checked against an independent reference model
  (a property test over every layout, and a fuzz target driving random
  clock walks). The model doesn't use `successor`, so it catches bugs the
  generators would share; for example a new millisecond starting at
  sequence 1, which keeps ids increasing and passed every earlier
  property test.
- Property test running both generators over every test layout,
  including zero-width fields and the full 64-bit timestamp.
- Compile-time check that the Base32 alphabet is 32 symbols in strictly
  increasing ASCII order.
- Document that `AtomicGenerator` ids are ordered by allocation, not by
  the order calls return, that it does not compile on 32-bit targets
  (checked for x86-linux and arm-linux-gnueabihf), and that
  lock-freedom needs a non-blocking clock.
- Document that a clock skew tolerance can make `nextRetrying` wait up
  to the tolerance, and that plain `initAfter` is not crash-safe.
- CI compiles the benchmark (`zig build examples`), compiles the tests
  for `aarch64-linux` and `riscv64-linux` (`zig build check -Dtarget=...`),
  and compiles the `Generator` tests for `x86-linux`
  (`zig build check-generator -Dtarget=x86-linux`).
- Package `examples/` with the library.

### Added
- `zid.UnixMillis`, what every clock's `now` returns: a struct with a
  `millis` field and `fromNanoseconds`, so the unit is written where a
  reading is made.
- `Config.name`: what `{f}` calls the id (`UserId(…)[t=…]`), so log
  lines say which id type they show. Display only; defaults to
  `OrderedId`.
- `zid.atomic_generator_supported`: whether the target has the 64-bit
  atomics `AtomicGenerator` needs, for code that builds for both 32- and
  64-bit targets.
- `AtomicGenerator`: generator that several threads can share for a
  single node id (compare-and-swap on the last id). Lock-free; does not
  compile on 32-bit targets, where `Generator` remains available.
- `Generator.nextRetrying` / `AtomicGenerator.nextRetrying`: wait out
  `SequenceExhausted` with a caller-supplied waiter; `zid.SpinWait`
  is a ready-made busy-wait.
- `clock_skew_tolerance_ms` option: absorb small backwards clock steps
  instead of returning `ClockMovedBackwards`. Default 0 (unchanged).
- `OrderedId.max_unix_millis`: the last Unix millisecond a type can
  represent.
- `examples/shared_generator`, run with `zig build run-shared-generator`.
- `OrderedId.writeString` and `OrderedId.fmtString()`: print the encoded
  id to a writer or through `{f}` without a temporary buffer.
- Encoding tests: fixed known vectors, an every-byte-in-every-position
  alphabet check, length checks, single-bit placement, and ordering
  across character boundaries. Strict decoding (uppercase only) is now
  covered by a test.
- `lastIssued()` on `Generator` and `AtomicGenerator`: read the most
  recent id so it can be stored and passed to `initAfter` after a
  restart.
- Property tests for the skew tolerance (it rejects exactly when the
  clock is behind by more than the tolerance), for `initAfter`, and for
  `AtomicGenerator` agreeing with `Generator` call for call under a
  random clock.
- MIT `LICENSE`, this changelog, and a macOS/Windows CI matrix.

- `initAfterTimestamp` on `Generator` and `AtomicGenerator`: resume after
  a whole reserved millisecond, for the reserve-ahead pattern (save a
  future timestamp before handing out ids up to it). README shows how.

- README examples are compiled and run (`readme_test.zig`, part of
  `zig build test`), and a test fails when a README block and its
  compiled version differ.
- `zig build examples` compiles every example without running it; CI
  runs it, so the benchmark can't stop building unnoticed.
- `Generator.Id` and `AtomicGenerator.Id`: the id type a generator makes.
- A test for `SystemClock`.

### Changed
- **Breaking:** a clock's `now` returns `zid.UnixMillis` instead of a
  bare `u64`. Custom clocks change `return ms;` to
  `return .{ .millis = ms };`. The built-in clocks share one
  nanoseconds-to-milliseconds conversion.
- Docs: zid uses Crockford's Base32 alphabet but not his lenient
  decoding (lowercase, `I`/`L` as `1`, `O` as `0`), so every id has
  exactly one string. Said plainly in the code and README now.
- The README's reserve-ahead test waits 20 ms instead of up to a second.
- **Breaking:** `Config.epoch` is required. It used to default to
  `.unix`, which with the common 41-bit timestamp runs out in 2039; a
  recent epoch such as 2025-01-01 lasts until 2094. Add
  `.epoch = .unix` to keep the old behaviour. The README and examples
  now use a 2025-01-01 epoch.
- On a 32-bit target, `AtomicGenerator` is one clear compile error
  ("needs 64-bit atomics ... use Generator there") instead of several
  from inside `std.atomic`, and the rest of the test suite builds and
  runs there. `zig build check-generator` is gone; `zig build check`
  covers 32-bit targets.
- The Base32 alphabet's compile-time check names the problem (wrong
  length, or which pair is out of order) instead of failing an assert.
- Both generators' `nextRetrying` share one implementation, which checks
  up front that the waiter has a `wait()` method (a clear compile error
  instead of one from inside the loop).
- Renamed `OrderedId.string()` to `fmtString()`: it returns a `{f}`
  formatter, not a string, and `toString` already names the conversion.
- The "ids strictly increase" check moved from `Generator.next` into
  `successor`, so `AtomicGenerator` is covered by it too.
- `Generator` and `AtomicGenerator` validate their type parameters with
  one shared check. `AtomicGenerator` now gives the same clear compile
  errors as `Generator`, and both reject a `now` that isn't a function
  taking `self: *ClockType`.
- The skew tolerance property test now also checks that a step back is
  only absorbed when it is within the tolerance.
- The encoding ordering test now covers the leading character's 60-bit
  boundary and checks strict ordering.
- Fuzz tests for `parse` and `fromRaw` now run against every layout in
  the property tests (including the 1-bit, 0-bit and 64-bit edge
  layouts), not just the 41/10/12 one.
- `ManualClock.advance` saturates at the maximum instead of panicking
  on overflow in safe build modes.
- README: the restart section now explains how a restart without
  `initAfter` can repeat ids, and that cross-node order is approximate.
- Sequencing rules live in one pure function (`successor`) shared by
  both generators. Behavior of `Generator` is unchanged.
