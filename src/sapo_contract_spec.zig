//! The checks of the spec of a `sapo.Contract` (decisions 22 and 56): its clauses, the shape of
//! each clause, and the places of `modifies`.

const std = @import("std");

/// The most places that the `modifies` of a contract gives.
pub const places_max = 16;

/// The result type of the function `clause`.
pub fn result_of(comptime clause_function: anytype) type {
    return @typeInfo(@TypeOf(clause_function)).@"fn".return_type.?;
}

/// The type of the function that a path names: the result and the arguments that the `ensures` of
/// `Spec` takes. With `old`, the value of `old` stands between them.
pub fn function_type_of(comptime Spec: type) type {
    if (!@hasDecl(Spec, "ensures")) @compileError("sapo.Contract: the contract of a path declares ensures, which gives the types of the function");
    const params = @typeInfo(@TypeOf(Spec.ensures)).@"fn".params;
    const before_len = if (@hasDecl(Spec, "old")) 2 else 1;
    if (params.len < before_len) @compileError("sapo.Contract: ensures of the contract of a path takes the result, and the value of old when the spec declares it");
    var types: [params.len - before_len]type = undefined;
    for (&types, params[before_len..]) |*T, param| T.* = param.type.?;
    const parameters = types;
    return @Fn(&parameters, &@splat(.{}), params[0].type.?, .{});
}

/// The clauses that a spec declares.
const clause_names = [_][]const u8{ "requires", "ensures", "modifies", "old", "decreases" };

/// Refuses a spec with no clause, a public declaration with another name, and a clause of the
/// wrong shape. sapo cannot see a declaration that is not `pub`, so a `requires` without `pub`
/// would hold for each value.
pub fn check_spec(comptime Function: type, comptime Spec: type) void {
    const decls = @typeInfo(Spec).@"struct".decls;
    if (decls.len == 0) @compileError("sapo.Contract: the spec declares no clause; declare pub fn requires, ensures, modifies, old or decreases");
    for (decls) |decl| {
        if (!is_clause_name(decl.name)) {
            @compileError("sapo.Contract: the spec declares " ++ decl.name ++ "; a spec declares only requires, ensures, modifies, old and decreases");
        }
    }
    const parameters_len = @typeInfo(Function).@"fn".params.len;
    if (@hasDecl(Spec, "requires")) check_clause("requires", Spec.requires, parameters_len, bool);
    if (@hasDecl(Spec, "modifies")) {
        check_clause("modifies", Spec.modifies, parameters_len, null);
        check_targets(result_of(Spec.modifies));
    }
    if (@hasDecl(Spec, "old")) {
        if (!@hasDecl(Spec, "ensures")) @compileError("sapo.Contract: old gives a value to ensures, and the spec declares no ensures");
        check_clause("old", Spec.old, parameters_len, null);
        const ensures_parameters = @typeInfo(@TypeOf(Spec.ensures)).@"fn".params;
        if (ensures_parameters.len > 1 and ensures_parameters[1].type != result_of(Spec.old)) {
            @compileError("sapo.Contract: ensures takes the value of old after the result, a " ++ @typeName(result_of(Spec.old)));
        }
    }
    if (@hasDecl(Spec, "ensures")) {
        const values_len = parameters_len + 1 + @intFromBool(@hasDecl(Spec, "old"));
        check_clause("ensures", Spec.ensures, values_len, bool);
    }
    if (@hasDecl(Spec, "decreases")) {
        check_clause("decreases", Spec.decreases, parameters_len, null);
        check_measure(result_of(Spec.decreases));
    }
}

/// Refuses a result of `decreases` that is not an unsigned integer or a tuple of them. A value
/// that is lower at each inner call ends the recursion only when it cannot fall forever.
fn check_measure(comptime Measure: type) void {
    const refusal = "sapo.Contract: decreases gives an unsigned integer or a tuple of them, not a " ++ @typeName(Measure) ++
        "; a signed value can fall forever";
    if (is_unsigned(Measure)) return;
    const fields = switch (@typeInfo(Measure)) {
        .@"struct" => |known| if (known.is_tuple and known.fields.len > 0) known.fields else @compileError(refusal),
        else => @compileError(refusal),
    };
    for (fields) |field| {
        if (!is_unsigned(field.type)) @compileError(refusal);
    }
}

/// Whether `T` is an unsigned integer with bits.
fn is_unsigned(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int => |int| int.signedness == .unsigned and int.bits > 0,
        else => false,
    };
}

fn is_clause_name(name: []const u8) bool {
    for (clause_names) |clause_name| {
        if (std.mem.eql(u8, name, clause_name)) return true;
    }
    return false;
}

/// Refuses a clause that is not a function of `len` parameters, or whose result is not `Result`.
fn check_clause(comptime name: []const u8, comptime clause_function: anytype, comptime len: usize, comptime Result: ?type) void {
    const info = switch (@typeInfo(@TypeOf(clause_function))) {
        .@"fn" => |known| known,
        else => @compileError("sapo.Contract: " ++ name ++ " of the spec is a function, not a " ++ @typeName(@TypeOf(clause_function))),
    };
    if (info.is_generic or info.is_var_args) @compileError("sapo.Contract: " ++ name ++ " of the spec cannot be generic");
    if (info.params.len != len) {
        @compileError(std.fmt.comptimePrint("sapo.Contract: {s} of the spec has {d} parameters, and must have {d}", .{ name, info.params.len, len }));
    }
    if (Result) |Expected| {
        if (info.return_type != Expected) @compileError("sapo.Contract: " ++ name ++ " of the spec gives a " ++ @typeName(Expected));
    }
}

/// Refuses a result of `modifies` that is not a tuple of mutable pointers and slices, or that
/// holds more than `places_max` of them.
fn check_targets(comptime Targets: type) void {
    const info = @typeInfo(Targets);
    if (info != .@"struct" or !info.@"struct".is_tuple) {
        @compileError("sapo.Contract: modifies gives a tuple of pointers and slices, not a " ++ @typeName(Targets));
    }
    if (info.@"struct".fields.len > places_max) {
        @compileError(std.fmt.comptimePrint("sapo.Contract: modifies gives more than {d} places", .{places_max}));
    }
    for (info.@"struct".fields) |field| {
        const pointer = switch (@typeInfo(field.type)) {
            .pointer => |known| known,
            else => @compileError("sapo.Contract: a place of modifies is a mutable pointer or slice, not a " ++ @typeName(field.type)),
        };
        const sized = pointer.size == .one or pointer.size == .slice;
        if (!sized or pointer.is_const) {
            @compileError("sapo.Contract: a place of modifies is a mutable pointer or slice, not a " ++ @typeName(field.type));
        }
    }
}
