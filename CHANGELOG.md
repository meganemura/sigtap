# Changelog

## [Unreleased]

- `sigtap run -- COMMAND...` runs a command and checks the calls of every Ruby process it starts against the project's RBS signatures. A call that breaks a signature is recorded and returns as it would without sigtap. The report lists each break once, with the shapes that broke it.
- A method is watched with a TracePoint, which adds no frame to the stack, and checked with RBS::Test's type checker.
- `--sample shapes:N` (the default, with N = 100) checks a call only when its shape is new for the method and takes the trace off a method after N calls in a row that repeat a shape. `--sample all` checks every call.
- `--narrow` lists the types a signature allows and no call used (`String?` where nil never arrives), with the number of calls behind each line.
- The signature folders, the checked folders, and the libraries come from the project's `Steepfile`.
- `--skip` leaves classes and methods alone. `--fail` turns a finding into exit 1. `--json` prints JSON lines. `--dir` keeps what each process wrote, and `sigtap report DIR` prints it again.
