//! Proof files that sapo refuses when it compiles them (decision 15). `zig build test` compiles
//! the proof file of each case on its own, and expects the error that `build.zig` names.

const sapo = @import("sapo");
const case = @import("refused").case;

comptime {
    const holder = if (@hasDecl(cases, case)) cases else if (@hasDecl(spec_cases, case)) spec_cases else private_cases;
    _ = sapo.manifest(@field(holder, case));
}

/// The cases of `sapo.private` (decision 51), in a file of their own.
const private_cases = @import("sapo_refused_test_private.zig").cases;
/// The cases of the spec of a contract (decisions 22 and 56), in a file of their own.
const spec_cases = @import("sapo_refused_test_spec.zig").cases;

fn twice(value: u8) u8 {
    return value *% 2;
}

fn same(value: u8) u8 {
    return value;
}

fn is_nothing(_: void, _: usize) bool {
    return true;
}

inline fn twice_inline(value: u8) u8 {
    return value *% 2;
}

fn twice_c(value: u8) callconv(.c) u8 {
    return value *% 2;
}

fn bump(counter: *u32) void {
    counter.* +%= 1;
}

/// A proof file whose only proof stubs `bump` with the contract of `Spec`.
fn BumpProofs(comptime Spec: type) type {
    return struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract(bump, Spec).stub} };
    };
}

const twice_contract = sapo.Contract(twice, struct {
    pub fn ensures(result: u8, value: u8) bool {
        return result == value *% 2;
    }
});

fn count(limit: u8) u8 {
    var index: u8 = 0;
    while (index < limit) : (index += 1) {}
    return index;
}

fn below(index: u8, limit: u8) bool {
    return index <= limit;
}

fn small(index: u8) bool {
    return index < 100;
}

fn index_of(index: u8) u8 {
    return index;
}

const count_invariant = sapo.loop_invariant(count, small, .{ .values = &.{"index"} });

fn falls_signed(index: u8) i16 {
    return 100 - @as(i16, index);
}

fn falls_wide(index: u16) u16 {
    return 100 - index;
}

fn falls_long(index: u8) struct { u8, u8, u8, u8, u8, u8, u8, u8, u8 } {
    return .{index} ** 9;
}

fn falls_pair_signed(index: u8) struct { u8, i8 } {
    return .{ 100 - index, 0 };
}

fn falls_generic(index: anytype) u8 {
    return 100 - index;
}

/// A module of one function, for the cases of automatic proofs.
const Module = struct {
    pub fn doubled(value: u8) u8 {
        return twice(value);
    }

    pub const Counter = struct {
        count: u8,
        pub fn sapo_invariant(_: Counter) bool {
            return true;
        }
        pub fn add(counter: *Counter) void {
            counter.count +%= 1;
        }
    };
};

/// A module of the cases of `.contracts`: a function that a set proves, and one that takes no
/// proof (decision 39).
const Contracted = struct {
    pub fn doubled(value: u8) u8 {
        return twice(value);
    }
    pub fn length(text: [*]const u8) usize {
        return text[0];
    }
};

const doubled_contract = sapo.Contract(Contracted.doubled, struct {
    pub fn requires(value: u8) bool {
        return value < 128;
    }
});

const length_contract = sapo.Contract(Contracted.length, struct {
    pub fn requires(text: [*]const u8) bool {
        return text[0] > 0;
    }
});

const cases = struct {
    pub const memory_zero = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .memory_mib = 0 };
    };

    pub const proofs_and_file = struct {
        pub fn proof_a() void {}
        pub const proofs = struct {
            pub fn proof_b() void {}
        };
    };

    pub const proofs_not_struct = struct {
        pub const proofs: u8 = 1;
    };

    pub const proofs_not_struct_type = struct {
        pub const proofs = u8;
    };

    pub const stub_twice = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{
            .stubs = &.{ sapo.stub(twice, same), sapo.stub(twice, same) },
        };
    };

    pub const stub_private_twice = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{
            .stubs = &.{ sapo.stub_private("lines.count", same), sapo.stub_private("lines.count", same) },
        };
    };

    pub const stub_private_path = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.stub_private("lines/scan.count", same)} };
    };

    pub const stub_private_name = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.stub_private("count", same)} };
    };

    pub const stub_private_long = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.stub_private("a." ++ "b" ** 255, same)} };
    };

    pub const contract_unchecked = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{twice_contract.stub} };
    };

    pub const stub_inline = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.stub(twice_inline, twice_inline)} };
    };

    pub const contract_extern = struct {
        const Spec = struct {
            pub fn requires(value: u8) bool {
                return value < 100;
            }
        };
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract(twice_c, Spec).stub} };
    };

    pub const undefined_invariants = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .undefined_reads = true, .loop_invariants = &.{count_invariant} };
    };

    pub const undefined_contract = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .undefined_reads = true, .contract = twice_contract.checked };
    };

    pub const object_bits_zero = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .object_bits = 0 };
    };

    pub const invariants_many = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &(.{count_invariant} ** (sapo.loop_invariants_max + 1)) };
    };

    pub const invariant_values = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, below, .{ .values = &.{ "index", "limit", "extra" } }),
        } };
    };

    pub const invariant_not_bool = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, index_of, .{ .values = &.{"index"} }),
        } };
    };

    pub const invariant_name = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"the index"} }),
        } };
    };

    pub const invariant_name_twice = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, below, .{ .values = &.{ "index", "index" } }),
        } };
    };

    pub const invariant_modifies_many = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .modifies = &.{ "m0", "m1", "m2", "m3", "m4", "m5", "m6", "m7", "m8", "m9", "m10", "m11", "m12", "m13", "m14", "m15", "m16" } }),
        } };
    };

    pub const decreases_signed = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .decreases = falls_signed }),
        } };
    };

    pub const decreases_tuple_signed = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .decreases = falls_pair_signed }),
        } };
    };

    pub const decreases_count = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .decreases = below }),
        } };
    };

    pub const decreases_type = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .decreases = falls_wide }),
        } };
    };

    pub const decreases_long = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .decreases = falls_long }),
        } };
    };

    pub const decreases_generic = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .decreases = falls_generic }),
        } };
    };

    pub const decreases_not_function = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .decreases = 100 }),
        } };
    };

    pub const invariant_option = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .decrease = falls_wide }),
        } };
    };

    pub const contract_old_without_ensures = BumpProofs(struct {
        pub fn old(counter: *u32) u32 {
            return counter.*;
        }
    });

    pub const contract_old_type = BumpProofs(struct {
        pub fn old(counter: *u32) u32 {
            return counter.*;
        }
        pub fn ensures(result: void, before: u64, counter: *u32) bool {
            _ = result;
            return counter.* == before;
        }
    });

    pub const contract_place_const = BumpProofs(struct {
        pub fn modifies(counter: *u32) struct { *const u32 } {
            return .{counter};
        }
    });

    pub const contract_places_not_tuple = BumpProofs(struct {
        pub fn modifies(counter: *u32) *u32 {
            return counter;
        }
    });

    pub const contract_places_many = BumpProofs(struct {
        const Places = struct { *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32, *u32 };
        pub fn modifies(counter: *u32) Places {
            const c = counter;
            return .{ c, c, c, c, c, c, c, c, c, c, c, c, c, c, c, c, c };
        }
    });

    pub const contract_clause_parameters = BumpProofs(struct {
        pub fn modifies() struct {} {
            return .{};
        }
    });

    pub const contract_requires_not_bool = BumpProofs(struct {
        pub fn requires(counter: *u32) u32 {
            return counter.*;
        }
    });

    pub const automatic_exclude_unknown = struct {
        pub const module = sapo.automatic(Module, .{ .exclude = &.{"halved"} });
    };

    pub const automatic_exclude_unknown_path = struct {
        pub const module = sapo.automatic(Module, .{ .exclude = &.{"Counter.adds"} });
    };

    pub const automatic_slice_zero = struct {
        pub const module = sapo.automatic(Module, .{ .slice_len_max = 0 });
    };

    pub const automatic_types_empty = struct {
        pub const module = sapo.automatic(Module, .{ .types = &.{} });
    };

    pub const automatic_exclude_instance = struct {
        pub const module = sapo.automatic(Module, .{ .exclude = &.{"doubled(u8)"} });
    };

    pub const automatic_types_of_unknown = struct {
        pub const module = sapo.automatic(Module, .{ .types_of = &.{.{ "halved", &.{u8} }} });
    };

    pub const automatic_types_of_empty = struct {
        pub const module = sapo.automatic(Module, .{ .types_of = &.{.{ "doubled", &.{} }} });
    };

    pub const automatic_and_proofs = struct {
        pub const module = sapo.automatic(Module, .{});
        pub const proofs = struct {
            pub fn proof_a() void {}
        };
    };

    pub const automatic_twice = struct {
        pub const first = sapo.automatic(Module, .{});
        pub const second = sapo.automatic(Module, .{});
    };

    pub const automatic_twice_method = struct {
        pub const first = sapo.automatic(Module, .{ .exclude = &.{"doubled"} });
        pub const second = sapo.automatic(Module, .{ .exclude = &.{"doubled"} });
    };

    pub const automatic_contract_unproved = struct {
        pub const module = sapo.automatic(Contracted, .{ .contracts = &.{twice_contract.checked} });
    };

    pub const automatic_contract_excluded = struct {
        pub const module = sapo.automatic(Contracted, .{ .exclude = &.{"doubled"}, .contracts = &.{doubled_contract.checked} });
    };

    pub const automatic_contract_refused = struct {
        pub const module = sapo.automatic(Contracted, .{ .contracts = &.{length_contract.checked} });
    };

    pub const automatic_contract_twice = struct {
        pub const module = sapo.automatic(Contracted, .{ .contracts = &.{ doubled_contract.checked, doubled_contract.checked } });
    };

    pub const type_any_signature = struct {
        pub fn proof_any() void {
            _ = sapo.any(TakesAny);
        }
        comptime {
            _ = &proof_any;
        }
    };
    pub const type_invariant_signature = struct {
        pub fn proof_rule() void {
            _ = sapo.any(CountsRule);
        }
        comptime {
            _ = &proof_rule;
        }
    };
    pub const new_slice_no_bits = struct {
        pub fn proof_new() void {
            _ = sapo.any_new_slice(void, 2);
        }
        comptime {
            _ = &proof_new;
        }
    };
    pub const new_sentinel_slice_no_bits = struct {
        pub fn proof_new() void {
            _ = sapo.any_new_sentinel_slice(void, {}, 2);
        }
        comptime {
            _ = &proof_new;
        }
    };
    pub const quantifier_len_max = struct {
        pub fn proof_all() void {
            sapo.assert(sapo.forall(sapo.quantifier_len_max + 1, 0, {}, is_nothing), "all");
        }
        comptime {
            _ = &proof_all;
        }
    };
    pub const quantifier_predicate = struct {
        pub fn proof_some() void {
            sapo.assert(sapo.exists(4, 0, 7, same), "some");
        }
        comptime {
            _ = &proof_some;
        }
    };
    pub const any_f80 = struct {
        pub fn proof_wide() void {
            _ = sapo.any(f80);
        }
        comptime {
            _ = &proof_wide;
        }
    };
};

/// A type whose `sapo_any` takes an argument.
const TakesAny = struct {
    value: u8,
    pub fn sapo_any(value: u8) TakesAny {
        return .{ .value = value };
    }
};

/// A type whose `sapo_invariant` gives a count.
const CountsRule = struct {
    value: u8,
    pub fn sapo_invariant(rule: CountsRule) u8 {
        return rule.value;
    }
};
