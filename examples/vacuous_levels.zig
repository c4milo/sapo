//! A module whose type makes its values with an assume that no value meets (decision 38).

const sapo = @import("sapo");

/// A volume level, from 1 to 10.
pub const Level = struct {
    value: u8,

    /// The levels from 1 to 10. The slip: the bounds of the assume are the wrong way round, so
    /// no value meets it, and no input reaches the call of an automatic proof.
    pub fn sapo_any() Level {
        const value = sapo.any(u8);
        sapo.assume(value >= 10 and value <= 1);
        return .{ .value = value };
    }
};

/// The level one step up, and at most 10.
pub fn raised(level: Level) Level {
    return .{ .value = @min(level.value + 1, 10) };
}
