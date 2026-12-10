# Changelog

## [Unreleased]

- `sigtap run -- COMMAND...` runs a command with RBS::Test's checks on in every Ruby process it starts. A call that breaks a signature is recorded and returns as it would without sigtap. The report lists each break once, with the shapes that broke it.
- `--sample shapes:N` (the default, with N = 100) checks a call only when its shape is new for the method and takes the wrapper off a method after N calls in a row that repeat a shape. `--sample all` checks every call.
- The signature folders, the checked folders, and the libraries come from the project's `Steepfile`.
- `--skip` leaves classes and methods alone. `--fail` turns a finding into exit 1. `--json` prints JSON lines. `--dir` keeps what each process wrote, and `sigtap report DIR` prints it again.
