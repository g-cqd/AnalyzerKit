// BoundedProcess moved to ProcessSupport, a target without IndexStoreDB, so a tool that only runs processes (fcheck's
// proofs) links no index store. Re-exported here so code that imports IndexStoreSupport for it keeps compiling.
@_exported public import ProcessSupport
