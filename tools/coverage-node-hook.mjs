// Loaded by tools/coverage.sh into every node process a suite starts
// (NODE_OPTIONS=--import). Node writes NODE_V8_COVERAGE only when a process
// exits on its own, and the suites stop their servers with a plain kill, so
// without this every server's coverage would be lost. Turning the signal into
// an ordinary exit is all it does.
for (const sig of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(sig, () => process.exit(0));
