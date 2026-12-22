//! The texts that the SARIF file of an example holds (decision 61): an alert for a check that fails,
//! at the function that an automatic proof proves, and one for an assert that no input reaches.

pub const automatic = [_][]const u8{
    "\"version\":\"2.1.0\"",
    "\"automationDetails\":{\"id\":\"sapo/automatic.",
    "{\"id\":\"integer_overflow\",\"shortDescription\":{\"text\":\"integer overflow\"}",
    "{\"ruleId\":\"integer_overflow\",\"level\":\"error\",\"message\":{\"text\":\"integer overflow\\nProof: automatic_average\\n    input u8 = ",
    " at argument 2 of average\\n    replay: add this test to the proof file, and run it with zig test:\\ntest \\\"replay automatic_average\\\" {\\n    sapo.replay(bytes.proof(\\\"average\\\"), &.{ ",
    "\"locations\":[{\"physicalLocation\":{\"artifactLocation\":{\"uri\":\"examples/automatic_bytes.zig\"},\"region\":{\"startLine\":15,\"startColumn\":15,\"endLine\":15,\"endColumn\":24}}}]",
    "{\"ruleId\":\"leak\",\"level\":\"error\",\"message\":{\"text\":\"the proof ends with memory that it allocated and did not free\\nProof: automatic_",
};

pub const vacuous = [_][]const u8{
    "{\"ruleId\":\"reach\",\"level\":\"warning\",\"message\":{\"text\":\"no input reaches this assert: a value below the range gives its low end\\nProof: proof_below_the_range_is_vacuous\"},\"locations\":[{\"physicalLocation\":{\"artifactLocation\":{\"uri\":\"examples/vacuous.zig\"},\"region\":{\"startLine\":21,\"startColumn\":16,",
    "{\"ruleId\":\"reach\",\"level\":\"warning\",\"message\":{\"text\":\"no input reaches the call of raised\\nProof: automatic_raised\"},\"locations\":[{\"physicalLocation\":{\"artifactLocation\":{\"uri\":\"examples/vacuous_levels.zig\"},\"region\":{\"startLine\":19,\"startColumn\":1,",
};
