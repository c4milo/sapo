//! A proof file with no proof (decision 62). The one type of the module states no rule, so the set
//! proves none of its functions. sapo names the type, says that the file declares no proof, and
//! exits with 2.

const sapo = @import("sapo");

const shapes = struct {
    pub const Rectangle = struct {
        width: u16,
        height: u16,

        pub fn area(rectangle: Rectangle) u32 {
            return @as(u32, rectangle.width) * rectangle.height;
        }
    };
};

pub const shapes_proofs = sapo.automatic(shapes, .{});
