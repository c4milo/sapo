//! The lines that the report writes for the examples of contracts (decisions 22, 56 and 65).
//! `checks.zig` reads them.

pub const clauses = [_][]const u8{
    "examples/contract.zig:39: note: [requires] the arguments meet the requires of the contract\n",
    "examples/contract.zig:111: note: [ensures] the result meets the ensures of the contract\n",
    "examples/contract.zig:188: note: [modifies] the code writes memory that modifies does not name\n",
    "examples/contract.zig:245: note: [modifies] the code writes memory that modifies does not name\n",
    "examples/contract.zig:187: note: [contract] the proof calls the function under its contract more than once; check one call in each proof\n",
};

pub const by_path = [_][]const u8{
    "examples/contract_by_path.zig:75: note: [ensures] the result meets the ensures of the contract\n",
    "examples/contract_by_path_messages.zig:15: note: [modifies] the code writes memory that modifies does not name\n",
};

pub const recursion = [_][]const u8{
    "sapo: proof_skip_contract: PROVED in ",
    "examples/recursion.zig:74: note: [requires] the arguments meet the requires of the contract\n",
    "    in skip_unbounded at examples/recursion.zig:74\n    in check at ",
    "examples/recursion.zig:31: note: [decreases] the call lowers the decreases value of the contract\n",
    "    in skip_group at examples/recursion.zig:31\n    in skip at examples/recursion.zig:22\n",
    "examples/recursion.zig:137: note: [contract] the function under the contract calls itself in a way that " ++
        "the stand-in of inner calls does not take, such as through a pointer\n",
};

pub const std_contracts = [_][]const u8{
    "examples/std_contracts.zig:15:15: note: [cover] the check takes the last byte too: SATISFIED\n",
    "examples/std_contracts.zig:92:16: note: [assert] each payload has a setting\n",
};
