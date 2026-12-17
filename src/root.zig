//! The root of a proof build: the build compiles it to C with the module `proofs`, the user's
//! proof file, and the module `sapo`. It installs sapo's panic handler, exports each proof as
//! `sapo_<proof>`, and exports the manifest the driver reads.

const sapo = @import("sapo");
const proofs = @import("proofs");

pub const panic = sapo.panic;

/// Tells sapo that this build is a proof build, so that `sapo.any` asks CBMC for its values.
pub const sapo_proof_root = true;

const manifest_text = sapo.manifest(proofs);
export const sapo_manifest: [manifest_text.len]u8 = manifest_text[0..manifest_text.len].*;

comptime {
    sapo.export_proofs(proofs);
}
