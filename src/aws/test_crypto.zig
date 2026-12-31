//! The crypto context of the tests that sign. A signature needs no random bytes.
const stdx = @import("stdx");

pub fn context() stdx.crypto.Context {
    return stdx.crypto.init(.detect(), .init(&no_random, NoRandom.fill));
}

var no_random: NoRandom = .{};

const NoRandom = struct {
    fn fill(_: *NoRandom, _: []u8) void {
        unreachable;
    }
};
