//! The root of a proof build: the build compiles it to C with the module `proofs`, the user's
//! proof file, and the module `sapo`. It installs sapo's panic handler, exports each proof as
//! `sapo_<proof>`, and exports the manifest and the architecture that the driver reads. The build
//! compiles it to LLVM IR too, for the safety checks that the C leaves out (decision 63).

const builtin = @import("builtin");
const sapo = @import("sapo");
const proofs = @import("proofs");

pub const panic = sapo.panic;

/// Tells sapo that this build is a proof build, so that `sapo.any` asks CBMC for its values.
pub const sapo_proof_root = true;

const manifest_text = sapo.manifest(proofs);
const sapo_manifest: [manifest_text.len]u8 = manifest_text[0..manifest_text.len].*;

/// Each function of an automatic set that takes no proof, with the reason (decision 31).
const skipped_text = sapo.skipped(proofs);
const sapo_skipped: [skipped_text.len]u8 = skipped_text[0..skipped_text.len].*;

/// The architecture the build compiles the proofs for. The driver gives CBMC the same one
/// (decision 7).
const architecture_text = @tagName(builtin.cpu.arch);
const sapo_architecture: [architecture_text.len]u8 = architecture_text[0..architecture_text.len].*;

comptime {
    sapo.export_proofs(proofs);
    // The driver reads these from the C alone, and the LLVM backend cannot export an empty array.
    if (builtin.object_format == .c) {
        @export(&sapo_manifest, .{ .name = "sapo_manifest" });
        @export(&sapo_skipped, .{ .name = "sapo_skipped" });
        @export(&sapo_architecture, .{ .name = "sapo_architecture" });
    }
}
