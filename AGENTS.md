# AGENTS.md

Context for agents that work in this repository.

## What this is

sigtap checks real calls against a project's RBS signatures while the code runs to its end.
It drives RBS::Test, records each break and never raises, reports each break once, and samples: it checks a call only when its shape is new for the method and takes the wrapper off a method that has gone quiet.

## Layout

- `lib/sigtap/setup.rb` is loaded with `-r` into every Ruby process of a watched command. It requires nothing until the first class body of the project ends, because the process may not have reached `Bundler.setup` yet.
- `lib/sigtap/rbs_test.rb` is the one file that touches RBS::Test, whose tester and hook are not a public API. `sig-deps/rbs_test.rbs` types the parts it calls.
- `lib/sigtap/sampling.rb` decides which calls are checked. `shape.rb` turns a value into the classes a report and a sample speak of.
- `lib/sigtap/ledger.rb` is what one process saw, written as one file when the process ends. `report.rb` is the union of the files of a run.
- `lib/sigtap/config.rb` and `steepfile.rb` say what is watched. `cli.rb` is the `sigtap` command.
- `test/run_test.rb` runs the real command on the small projects under `test/fixtures/`. `test/parts_test.rb` covers the pure parts.

## Visibility

This repository is intended for public release.
Write all committed text in English. `README.ja.md` is the one Japanese file and follows `README.md` in the same commit, one sentence per line, with no em dash.
Do not reference private tools, private repositories, or internal working documents in committed content.

## Rules

- The one runtime dependency is `rbs`, at one major version. Development dependencies are pinned exactly. Add a dependency only with the owner's approval.
- sigtap never raises into the watched code and never changes what a call returns. What it cannot watch becomes a `not watched:` line.
- A report holds shapes (class names), never values.
- `lib/sigtap/setup.rb` requires nothing at load, not even a default gem.
- `lib/` carries rbs-inline type comments. A change to `lib/` keeps `bundle exec steep check` clean and regenerates `sig/generated/` in the same commit.
- A number in the README comes from a run. Say what ran and on which Ruby.
- Every change a user can notice adds a line under `## [Unreleased]` in `CHANGELOG.md`.
- Comments say why. Each file starts with its responsibility.
- `main` is pushed directly.
- A release or a change of the repository's visibility is the owner's to run.

## Commands

- `bundle exec bin/test` runs every test. `bundle exec bin/test test/parts_test.rb` runs one file.
- `bundle exec rbs-inline --output=sig/generated lib` writes `sig/generated/`.
- `bundle exec steep check` checks `lib/` against `sig/` and `sig-deps/`.
- `cd test/fixtures/shop && bundle exec ../../../exe/sigtap run -- ruby visit.rb` runs the command on the example.
