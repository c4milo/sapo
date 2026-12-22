//! Runs the selected proofs, and writes what each one gives: its report, its coverage, and the files
//! that the build asked for.

const std = @import("std");
const Locator = @import("locate.zig").Locator;
const main = @import("main.zig");
const main_prove = @import("main_prove.zig");
const main_runs = @import("main_runs.zig");
const Runs = main_runs.Runs;
const manifest = @import("manifest.zig");
const output_file = @import("output_file.zig");
const report = @import("report.zig");
const report_coverage = @import("report_coverage.zig");
const report_sarif = @import("report_sarif.zig");

/// What the proofs gave for the files that the arguments ask for.
const Files = struct {
    /// The files whose lines the coverage gives.
    scope: report_coverage.Scope,
    covered: std.ArrayList(report_coverage.Proof) = .empty,
    /// The results of the SARIF file, or null when the arguments ask for none.
    failures: ?report_sarif.Results = null,

    fn init(context: *const main.Context, arguments: main.Arguments, locator: *Locator, cwd: []const u8) !Files {
        const scope: report_coverage.Scope = .{ .library = locator.library, .sapo = report_coverage.sapo_directory(arguments.modules) };
        if (arguments.sarif_path == null) return .{ .scope = scope };
        // The first --module= names the proof file. The driver takes none when it runs by hand.
        const proof_file = if (arguments.modules.len > 0) arguments.modules[0] else arguments.c_path;
        return .{ .scope = scope, .failures = .{
            .arena = context.arena,
            .places = try .init(context.arena, context.io, locator, cwd, arguments.project, proof_file),
            .cwd = cwd,
        } };
    }

    /// Keeps what `proof` gave, before the driver frees its run, and writes its lines of coverage.
    fn keep(files: *Files, context: *const main.Context, cwd: []const u8, proof: manifest.Proof, proved: main_prove.Proved) !void {
        if (proved.coverage) |lines| try report_coverage.keep_proof(context.arena, context.out, files.scope, cwd, proof.name, lines, &files.covered);
        if (files.failures) |*results| try results.add_proof(proof, proved.outcome);
    }

    /// Writes each file. Returns false when the driver cannot write one, after it wrote why.
    fn write(files: *Files, context: *const main.Context, arguments: main.Arguments) !bool {
        if (arguments.coverage_path) |path| {
            const lcov = try report_coverage.lcov_file(context.arena, files.covered.items);
            if (!try output_file.write(context.io, context.out, context.errors, "coverage", path, lcov)) return false;
        }
        const path = arguments.sarif_path orelse return true;
        const name = try std.fmt.allocPrint(context.arena, "{s}.{t}", .{ main.proof_stem(arguments), arguments.architecture });
        const sarif = try files.failures.?.file(context.features, name);
        return output_file.write(context.io, context.out, context.errors, "SARIF file", path, sarif);
    }
};

/// Runs each selected proof, writes its report, and then writes the files that the
/// arguments ask for: the LCOV file of the coverage and the SARIF file of the failures.
/// Returns the count of the proofs that gave the result they expect, or null when the driver
/// cannot go on, after it wrote why.
pub fn report_runs(
    context: *const main.Context,
    arguments: main.Arguments,
    locator: *Locator,
    cwd: []const u8,
    runs: *Runs,
    rewritten_path: []const u8,
    selected: []const manifest.Proof,
) !?usize {
    var passed: usize = 0;
    var files: Files = try .init(context, arguments, locator, cwd);
    for (selected, 0..) |proof, index| {
        main_runs.start_runs(context, runs, arguments, rewritten_path, selected, index) catch |failure| {
            runs.cancel(index);
            if (failure != error.MemoryWaitTooLong) try context.errors.print("sapo: cannot lock the memory of a run: {s}\n", .{@errorName(failure)});
            return null;
        };
        const proved = runs.finish(index) catch |failure| {
            runs.cancel(index + 1);
            try context.errors.print("sapo: cannot run {s}: {s}\n", .{ arguments.cbmc_program, @errorName(failure) });
            return null;
        };
        const verdict = try report.write_proof(context.out, context.arena, locator, cwd, proof, proved.outcome, proved.seconds);
        try files.keep(context, cwd, proof, proved);
        runs.release(index);
        if (verdict.passes()) passed += 1;
        try context.out.flush();
    }
    return if (try files.write(context, arguments)) passed else null;
}
