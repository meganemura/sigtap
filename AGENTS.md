# AGENTS.md

Context for agents that work in this repository.

## What this is

sigtap checks real calls against a project's RBS signatures while the code runs to its end.
It sets a TracePoint on each method that has a signature, checks what the trace saw with RBS::Test's type checker, records each break and never raises, reports each break once, and samples: it checks a call only when its shape is new for the method or has broken the signature before, and lets a method go after many calls in a row that repeat a shape.

## Layout

- `lib/sigtap/setup.rb` is loaded with `-r` into every Ruby process of a watched command. It requires nothing until the first class body of the project ends, because the process may not have reached `Bundler.setup` yet.
- `lib/sigtap/signatures.rb` is loaded only by `sigtap run`. It loads the project's signatures once, before the command starts, and writes what a watched process needs of them to `plan.json` in the run's folder: the methods of each class the project's signatures declare, and the few declarations RBS::Test's checker asks for, as RBS text. It reads the plan back before it writes it, and a class whose method types do not read back the same is not watched.
- `lib/sigtap/plan.rb` writes and reads that file. A watched process reads it in place of the signature files, and parses a class's method types when the class body first ends.
- `lib/sigtap/tap.rb` sets the traces and checks against the plan. It is the one file that calls RBS::Test, whose type checker and call record are not a public API, and the plan's signatures stand where RBS::Test expects its own method definitions. `defaults.rb` reads which optional parameters have a default that is never nil.
- `lib/sigtap/sampling.rb` decides which calls are checked. `shape.rb` turns a value into the classes a report speaks of, and into what a sample tells calls apart by.
- `lib/sigtap/narrowing.rb` keeps, for `--narrow`, which types of an optional or a union no call has used yet.
- `lib/sigtap/untyped.rb` keeps, for `--untyped`, the shapes the calls gave where a signature says `untyped`.
- `lib/sigtap/frames.rb` watches, for `--ivars`, the library frames whose self is an object of a project class, and names each one that wrote an instance variable the signatures type.
- `lib/sigtap/ledger.rb` is what one process saw, written as one file when the process ends. `report.rb` is the union of the files of a run.
- `lib/sigtap/config.rb` and `steepfile.rb` say what is watched. `cli.rb` is the `sigtap` command.
- `test/run_test.rb` runs the real command on the small projects under `test/fixtures/`. `test/parts_test.rb` covers the pure parts.

## Visibility

This repository is intended for public release.
Write all committed text in English. `README.ja.md` is the one Japanese file and follows `README.md` in the same commit, one sentence per line, with no em dash.
Do not reference private tools, private repositories, or internal working documents in committed content.

## Rules

- The one runtime dependency is `rbs`, at one major version. Development dependencies are pinned exactly. Add a dependency only with the owner's approval.
- sigtap never raises into the watched code, never changes what a call returns, and adds no frame to the stack. It never keeps an exception that is not its own either: one that a timeout, another thread, or a signal sends waits while sigtap works (`Tap::NOT_NOW`) and is raised in the watched code after. `test/fixtures/edges` holds the cases; its output is the same watched and not. What sigtap cannot watch becomes a `not watched:` line or a count.
- A finding that is not a real break is worse than a miss. Where a trace cannot tell (a nil that may be a default, a nil after a raise), sigtap does not report. A wrong value that the method raised for in every call is a `refused:` line, not a finding.
- A report holds shapes (class names), never values.
- `lib/sigtap/setup.rb` requires nothing at load, not even a default gem.
- `lib/` carries rbs-inline type comments. A change to `lib/` keeps `bundle exec steep check` clean and regenerates `sig/generated/` in the same commit.
- A number in the README comes from a run. Say what ran and on which Ruby.
- Every change a user can notice adds a line under `## [Unreleased]` in `CHANGELOG.md`.
- Comments say why. Each file starts with its responsibility.
- `main` is pushed directly.
- A release or a change of the repository's visibility is the owner's to run. A commit that changes `lib/sigtap/version.rb` and lands on `main` starts `.github/workflows/release.yml`; `docs/releasing.md` has the steps.

## Commands

- `bundle exec bin/test` runs every test. `bundle exec bin/test test/parts_test.rb` runs one file.
- `bundle exec rbs-inline --output=sig/generated lib` writes `sig/generated/`.
- `bundle exec steep check` checks `lib/` against `sig/` and `sig-deps/`, which corrects signatures of Ruby that `lib/` calls and is not shipped.
- `cd test/fixtures/shop && bundle exec ../../../exe/sigtap run -- ruby visit.rb` runs the command on the example.
