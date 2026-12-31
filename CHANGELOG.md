# Changelog

## [Unreleased]

- An interface method with both required and optional keywords can be implemented by a method taking one positional Hash. sigtap no longer reports a mismatch for that shape.
- When a class constant changes during a run, sigtap checks sampled values against the current class. Previously it kept using the first class it found.
- The JSON rows of `--untyped` have `seen`: for each shape, how many calls gave it and the line in the tests or scripts where the first of them started.
- A test that stubs `Process.pid`, as a test of fork handling does, no longer makes a run lose the calls and the findings seen before it. The report then named only a part of the run and could say `0 findings` for the rest.
- `run --ivars` watches for library code that writes an instance variable the project's signatures type, on an object of a project class. Each write is a `refuted: H_lib_ivar_frame:` line, or `refuted: H_rails_generated:` for a method Rails generates for a model, naming the library method that wrote it, and `--fail` counts it. Action View giving a view its controller's variables, and a controller test resetting a controller's variables between requests, are `modeled:` lines instead.
- A method whose signature carries `%a{hypothesis: H_static}`, as a type derived from a static reading of the source does, is checked against that reading: where, at the end of a process, another body answers the method (a later `define_method`, a module prepended ahead of it, a removal), the report has a `refuted: H_static:` line naming what answers instead, and `--fail` counts it. Any other `%a{hypothesis: NAME}`, such as `H_closed`, is checked the same way and named in its own line.
- `run --only NAMES` watches only the named classes and methods. The others count as not watched, with the reason that `--only` does not name them.
- A watched call costs about a tenth less: sampling finds a method by identity and tells plain values apart by their class, with no name built on each call.
- `sigtap diff BASE NEW` lists the findings a run added and the ones it lost against another, from `--dir` folders or `--json` output, and exits 1 when one is new.
- `--methods` gives each watched method the calls the run made of it, and says `never called` for one it made none of. `--json` lists the watched methods with the same counts.
- A `Steepfile` that checks a file, such as `check "lib/shop/cart.rb"`, now has that file watched. Earlier versions read every entry as a folder and watched nothing for a file.
- The gem needs Ruby 3.4 or later. Ruby 3.3 is no longer supported.
- `run --dir` now exits with status 2 before starting the command if the directory contains `plan.json` or JSON Lines files. Earlier versions deleted them. Both `run` and `report` treat directory names literally.

- An exception message with invalid bytes no longer prevents a process from reporting what it saw. Sigtap replaces unreadable bytes before writing UTF-8.

- When same-named methods share a source line, sigtap treats a nil as caller-supplied only if all their defaults for that parameter rule out nil.

- Describing arrays and hashes bypasses overridden collection methods that could hide a finding.

- Findings for arrays show the element types in the checker's evenly spaced sample, so a mismatch beyond the first three entries can be seen.

- Argument snapshots skip recursive calls for repeated references and avoid rewriting long flat arrays.

- Changes inside nested arrays and hash values no longer change the argument type seen by the checker within the snapshot limits. Snapshots preserve cycles and shared references.

- Sigtap now checks the original elements of plain Array and Hash arguments when a method replaces them in place. A method can return the same collection with a different element type.

- A child process that runs checked Ruby code after sigtap writes its report now marks the run incomplete, including when an earlier exit handler makes the first call.

- `sigtap run` reports when a child process loaded a checked Ruby file before sigtap started. With `--fail`, an incomplete run now exits with 1 if the command passed.

- `sigtap run -- ruby -r...` watches project classes as they load, including calls made by their exit handlers.

- The gem's RBS manifest loads the signatures it references from `rbs`, `logger`, `prism`, `optparse`, `stringio`.

- `sigtap run` checks calls under rbs 4.3 without emitting a deprecation warning or dropping methods. It respects `implicitly-returns-nil` annotations on members and overloads.

- `sigtap run` loads RBS dependencies from each signature directory's `manifest.yaml`, including in a checkout without a Steepfile.

- The generated RBS marks `Sigtap::Steepfile.collect` private, matching Ruby.

## [0.1.0] - 2026-12-11

- `sigtap run -- COMMAND...` runs a command and checks the calls of every Ruby process it starts against the project's RBS signatures. A call that breaks a signature is recorded and returns as it would without sigtap. The report lists each break once, with the shapes that broke it.
- A method is watched with a TracePoint, which adds no frame to the stack, and checked with RBS::Test's type checker.
- `--sample shapes:N` checks a call only when its shape is new for the method, and takes the trace off a method after N calls in a row that repeat a shape. The default is `shapes:10000`. `--sample shapes` never lets a method go, and `--sample all` checks every call.
- A shape is the classes of a call's arguments and of what it returned. A Symbol, `true`, and `false` count by value, so a signature that lists symbols (`:asc | :desc`) is checked for each symbol that arrives.
- The number at the end of a finding is how many calls broke the signature that way. A shape that broke a signature is checked again on each call, so a call that repeats the shape and keeps the signature is not counted. The first calls of a finding say where they came from, so a repeat from another line is in `called from`.
- A value that its signature rules out, given only in calls that ended in a raise, is a `refused:` line and no finding: the code did not take it, as in a test of that refusal. `--fail` and the number of findings do not count it. A finding says how many of its calls did not return, and the JSON has `left` on a finding, a `refused` row, and `refused` in the summary.
- A line of a method that sampling let go says `before it was let go` after its number of calls. `--narrow` no longer holds on to a method until a call has used every type. The JSON summary has `shapes` beside `checks`.
- `--narrow` lists the types a signature allows and no call used (`String?` where nil never arrives), with the number of calls behind each line.
- `--narrow` takes a union inside an optional (`(String | IO)?`) apart, so it can say that no call gave an `IO`. A forked child that made no call of its own no longer adds its parent's calls a second time.
- A finding names the parameter that got the wrong value (`argument price expected ...`), and a line under it says where the method is defined, which lines called it, and which line outside the checked code led there. A `narrow:` line ends with where the method is defined. The JSON rows carry the same as `name`, `at`, `from`, and `entered`.
- A nil that a method returns after a rescue of its own is checked as its return value. sigtap counts raises and the rescue clauses that take them, and leaves out only a nil that a raise or a throw still in flight explains. A method that retries is one call.
- `sigtap run` loads the signatures once, before the command starts, and each watched process reads what it needs of them from one file, `plan.json`, in the run's folder. Before, every watched process loaded the whole RBS environment: 0.7 s in each for a project with 65 classes in its signatures, against 0.2 s now. A suite that starts 62 watched processes went from 68 s to 48 s (20 s plain, Ruby 3.4). The file is gone when the run ends. A process that `sigtap run` did not start finds no file and is a `not watched: 1 process:` line.
- A check leaves the values it looks at as they were. Before, the check of a list of more than 100 elements picked them with `rand`, so the watched code got other random numbers than it gets alone; the check of an `Enumerator[...]` ran the enumerator, so one that reads a file or a socket was empty when the code came to it; and a method that returned a `BasicObject` raised `NoMethodError`. Now a long list is looked at in even steps, an Enumerator is checked by its class, and no method is called on a value to ask whether it is nil.
- A check no longer loads a class that waits on an `autoload`: a value is never of a class that is not loaded yet. A check of a record type (`{ total: Integer }`) no longer asks a hash with a default block for a key it lacks, which made the hash keep a new key; such a key passes.
- A check is faster. It keeps the class a type names and what an alias stands for, where RBS::Test looked both up in the signatures for each value. 200,000 checks of two small methods (`--sample all`, Ruby 3.4) took 17 s and take 6 s.
- An exception that a timeout, another thread, or a signal sends no longer makes a finding of the methods it leaves through. It is often raised in sigtap's own code, at the end of a check it waited for, where Ruby tells a trace of no raise: the watched methods it then left looked as if they had returned nil. In rare runs it could also leave sigtap's record of a call half written, and the next return raised an `ArgumentError` in the watched code.
- `--untyped` lists each argument and return value whose signature says `untyped`, with the shapes the calls gave there and the number of calls. `sigtap report` prints the same lines, and the JSON has an `untyped` row for each.
- A `narrow:` line reads `no call gave` or `no call returned`. A call that ended in a raise is not counted for the return value, and the line says how many such calls there were.
- The report counts what the signatures describe and sigtap did not look at: methods that run in C, methods with a parameter that has no name, methods marked to skip, and classes the run did not load. `--methods` names each of them and each watched method, and the JSON has a `not_watched` row for each.
- A class that the signatures describe and another library or Ruby defines is counted as one with no class body in the checked code, and no longer as not loaded. An `attr_writer` is counted with the methods that run in C.
- A process that could not start watching (it cannot load rbs, or its settings are wrong) has a line in the report with the error: `not watched: 1 process: Gem::ConflictError: ...`. The last line no longer counts it as a watched process, and `--fail` exits 1 for it. Before, such a process only wrote one line to its stderr, and the report read as a run with no finding.
- An exception that a timeout, another thread, or a signal sends while sigtap checks a call reaches the watched code when the check is done. Before, sigtap took it for an error of its own, wrote a `not watched:` line, and the code that was meant to stop ran on.
- A TERM sent to `sigtap run` goes on to the command, and sigtap prints the report of what the command saw until then and exits with 128 plus the signal. An interrupt from the terminal no longer ends sigtap before the report. Before, the command ran on with no one to print its report.
- A class with no body (`Data.define`, `Struct.new`, `Class.new` with a block) is watched when the body of the class around it ends.
- The last line says how many calls were seen and in how many shapes (`13 calls in 9 shapes`), and no longer `9 of 13 calls checked`.
- The last line counts each method and each class once, however many processes watched it, and counts only classes with a watched method. It names sampling only when sampling let a method go. The JSON summary has the same keys in every run.
- The signature folders, the checked folders, and the libraries come from the project's `Steepfile`.
- `--skip` leaves classes and methods alone. `--fail` turns a finding into exit 1. `--json` prints JSON lines. `--dir` keeps what each process wrote, and `sigtap report DIR` prints it again.
