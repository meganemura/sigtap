# Changelog

## [Unreleased]

- `sigtap run -- COMMAND...` runs a command and checks the calls of every Ruby process it starts against the project's RBS signatures. A call that breaks a signature is recorded and returns as it would without sigtap. The report lists each break once, with the shapes that broke it.
- A method is watched with a TracePoint, which adds no frame to the stack, and checked with RBS::Test's type checker.
- `--sample shapes:N` checks a call only when its shape is new for the method, and takes the trace off a method after N calls in a row that repeat a shape. The default is `shapes:10000`. `--sample shapes` never lets a method go, and `--sample all` checks every call.
- A shape is the classes of a call's arguments and of what it returned. A Symbol, `true`, and `false` count by value, so a signature that lists symbols (`:asc | :desc`) is checked for each symbol that arrives.
- The number at the end of a finding is how many calls broke the signature that way. A shape that broke a signature is checked again on each call, so a call that repeats the shape and keeps the signature is not counted. The first calls of a finding say where they came from, so a repeat from another line is in `called from`.
- A line of a method that sampling let go says `before it was let go` after its number of calls. `--narrow` no longer holds on to a method until a call has used every type. The JSON summary has `shapes` beside `checks`.
- `--narrow` lists the types a signature allows and no call used (`String?` where nil never arrives), with the number of calls behind each line.
- `--narrow` takes a union inside an optional (`(String | IO)?`) apart, so it can say that no call gave an `IO`. A forked child that made no call of its own no longer adds its parent's calls a second time.
- A finding names the parameter that got the wrong value (`argument price expected ...`), and a line under it says where the method is defined, which lines called it, and which line outside the checked code led there. A `narrow:` line ends with where the method is defined. The JSON rows carry the same as `name`, `at`, `from`, and `entered`.
- A nil that a method returns after a rescue of its own is checked as its return value. sigtap counts raises and the rescue clauses that take them, and leaves out only a nil that a raise or a throw still in flight explains. A method that retries is one call.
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
