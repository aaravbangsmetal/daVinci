//! Run with: zig test src/model/property-long.zig -O ReleaseSafe --test-filter "one million"

const property = @import("property-test.zig");

test "one million seeded layout actions preserve invariants" {
    try property.runSequences(100, 10_000);
}
