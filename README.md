# sigtap

Check real calls against your RBS signatures while the code runs to its end.

rbs comes with a runtime checker, [RBS::Test](https://github.com/ruby/rbs/blob/master/docs/sigs.md). sigtap uses its type checker and replaces the rest:

- **It never stops the code.** RBS::Test raises at the first call that breaks a signature. sigtap records the break and lets the call return, so one run shows every break.
- **It adds nothing the code can see.** RBS::Test wraps each method in a method of the same name, which puts a frame on the stack. sigtap sets a TracePoint on the method instead. Code that reads its caller sees what it always sees.
- **It reports each break once.** Calls that break the same expectation of the same method are one line, with the shapes that broke it and never a value.
- **It checks each shape once.** A check costs far more than the call it checks. sigtap checks a call in full only when its shape is new for the method: the classes of its arguments and of what it returned, and the value itself for a Symbol, `true`, and `false`, because signatures list those (`:asc | :desc`). A shape that broke a signature is checked again on each call, so the number on a finding counts the calls that broke it and no other.

It reads the signature folders, the checked folders, and the libraries from the project's `Steepfile`, so there is nothing to configure in a project that already runs Steep.
It also loads the RBS libraries listed under `dependencies` in each signature folder's `manifest.yaml`, even without a `Steepfile`.

## Getting started

```ruby
# Gemfile
gem "sigtap", group: :test, require: false
```

```console
$ bundle exec sigtap run -- bundle exec rake test
...
Shop::Cart#add: argument price expected ::Integer, given Float (1 call)
  at lib/shop/cart.rb:9, called from visit.rb:10
Shop::Cart#total: return expected ::Integer, given Float (1 call)
  at lib/shop/cart.rb:14, called from visit.rb:11
Shop::Pricing.discount: argument code expected ::String, given nil (3 calls)
  at lib/shop/pricing.rb:5, called from visit.rb:14
Shop::Pricing.label: return expected ::String, given nil (1 call)
  at lib/shop/pricing.rb:9, called from visit.rb:16
4 findings: 7 methods of 2 classes watched in 1 process, 13 calls in 9 shapes
```

The command runs as it always does, and its exit status is the status of `sigtap run`. The report follows its output. Each finding is a question for the reader: is the code wrong, or the signature? The number at its end is how many calls broke the signature that way. The last line says how many calls sigtap saw, and in how many shapes: a call is checked in full when its shape is new for the method, and every other call repeated a shape.

The line under a finding says where to look: where the method is defined, and up to three lines that made the call. When the caller is checked code itself, `entered from` names the first line of the project outside the checked code on the way there, which is the test or the script that started it:

```
Chain.weigh: argument parcel expected ::String, given Array[Integer] (2 calls)
  at lib/chain.rb:8, called from lib/chain.rb:6, entered from ship.rb:7, ship.rb:8
```

A value that its signature rules out is a finding when the method took it and returned. When every call that gave the value ended in a raise, the code did not take it, and that is most often a test of the refusal. Such a value has a line of its own:

```
refused: Pick.only: argument order expected :rule, given Symbol (1 call, none returned)
  at lib/pick.rb:11, called from lib/pick.rb:26
```

`--fail` and the number of findings do not count a `refused:` line. When some of the calls returned, the line is a finding and says how many did not (`(5 calls, 2 did not return)`). In the JSON, a finding has `left`, the number of its calls that did not return, and a refused value is a `{"refused": ...}` row with the keys of a finding.

sigtap watches every Ruby process the command starts, and adds up what each one saw.

A TERM sent to `sigtap run` goes on to the command. sigtap waits for the command to end, prints the report of what it saw until then, and exits with 128 plus the signal. An interrupt from the terminal reaches the command by itself, and sigtap stays to print the report.

## Commands

- `sigtap run [options] -- COMMAND...` runs COMMAND with watching on and prints the report.
  - `--sample POLICY`: `shapes:N` checks a call only when its shape is new for the method, and takes the trace off a method after N calls in a row that repeat a shape: a break that comes later is not seen. The default is `shapes:10000`. `shapes` never takes a trace off, and a run that calls one method millions of times pays for each call (see [What it costs](#what-it-costs)). `all` checks every call.
  - `--skip NAMES`: classes and methods to leave alone, separated by commas: `Shop::Cart,Shop::Cart#add,Shop::Pricing.discount`.
  - `--only NAMES`: watch only these classes and methods, separated by commas, and leave the rest of the signatures alone. A run that checks a change can watch just the methods whose signatures it changed.
  - `--narrow`: also list the types a signature allows and no call used. See below.
  - `--untyped`: also list where a signature says `untyped`, with the shapes the calls gave there. See below.
  - `--ivars`: also watch for library code that writes an instance variable the signatures type. See below.
  - `--fail`: If the command succeeds, exit with status 1 when sigtap finds a signature mismatch or reports a monitoring error (`trouble` in JSON). If the command fails, keep its exit status.
  - `--json`: print the report as JSON lines.
  - `--methods`: print every method by name in place of the report: the ones that were watched, each with the calls the run made of it (`never called` for none), and the ones that were not, each with its reason. A type the run vouches for is the type of a method it called.
  - `--dir DIR`: keep the file each process wrote in DIR.
    Use a fresh directory. If it contains `plan.json` or a `*.jsonl` file, sigtap leaves the files in place and exits 2 before starting the command.
- `sigtap report DIR [--json] [--methods]` prints the report of a folder that `run --dir` left. It exits 1 for a signature mismatch or a monitoring error. Suggestions alone leave the exit status at 0.
- `sigtap diff BASE NEW [--json]` lists the findings NEW has and BASE does not (`new:`) and the ones BASE had and NEW does not (`gone:`). Each side is a folder `run --dir` left or the output of `--json`. A finding is the same when its method, its place, and the type expected there are. It exits 1 when a finding is new, so a script can ask whether a change added a break.

## Signatures that allow more than the calls use

A signature can be right and still too wide: `String?` where nil never arrives, `Integer | String` where no caller passes a String. `--narrow` lists those places, with the number of calls that stand behind each line:

```console
$ bundle exec sigtap run --narrow -- bundle exec rake test
...
narrow: Depot.find: argument id is ::Integer | ::String, no call gave ::String (4 calls) at lib/depot.rb:5
narrow: Depot.find: argument note is ::String?, no call gave ::String (4 calls) at lib/depot.rb:5
narrow: Depot.find: return is ::String?, no call returned nil (4 calls) at lib/depot.rb:5
narrow: Depot.fetch: return is ::String?, no call returned nil (1 call, 1 more did not return) at lib/depot.rb:19
```

A line says what the calls of this run did, and not what the code can do: a path no call took may still give the type. So a line is evidence, and the reader decides: a narrower signature, or a test that was never written. It is not a finding, and `--fail` does not count it. A union that is there on purpose has a line too: a parameter typed `IO | StringIO`, so that a test can capture the output, has one as long as no test passes an `IO`.

sigtap looks at the arguments and the return value of a method whose signature has one overload, where the type is an optional (`T?`) or a union. A type counts as not used only when no process of the run used it. A call that ended in a raise returned nothing: it is not counted for the return value, and the line says how many such calls there were. A method that sampling let go has `before it was let go` after its number of calls: the line says nothing of the calls after that.

## Signatures that say `untyped`

The checker accepts any value where a signature says `untyped`, so no call breaks it and the report says nothing of it. `--untyped` lists those places, with the shapes the calls gave there:

```console
$ bundle exec sigtap run --untyped -- bundle exec rake test
...
untyped: Depot.store: argument note, calls gave String, nil (4 calls) at lib/depot.rb:25
untyped: Depot.store: return, calls returned Integer, String (3 calls) at lib/depot.rb:25
```

A line is evidence for writing a real type, and the reader decides which one: the calls of this run may not show every shape the code takes. It is not a finding: `--fail` and the last line do not count it. The JSON row is `{"untyped": {"method", "where", "given", "calls", "at", "seen"}}`. `seen` has, for each shape, how many calls gave it and the line of the first one: the test or the script where the call started, or the caller when that is not checked code.

sigtap looks at the arguments and the return value of a method whose signature has one overload, where the type is `untyped` itself. `untyped` inside another type (`Array[untyped]`, `untyped?`) is not listed. A line names at most 6 shapes, and ends with `...` when the calls gave more. A call that ended in a raise returned nothing, so it is not counted for the return value. `--untyped` does not change sampling: a method that sampling lets go keeps the shapes it had, and its line says `before it was let go`.

## Instance variables that library code writes

A type of an instance variable that is derived from the project's own writes holds only while no code outside the project writes that variable. `--ivars` watches for such writes on the instance variables the project's signatures give a type that is not `untyped`, on objects of the project's classes.

A library frame whose self is such an object, including a C call on it such as `instance_variable_set`, keeps the variables' values when it starts, and what changed by its end is its write. A project frame inside it, such as a block the library yields to or the project's own writer that the library calls, is the project's own write and is not counted. A write is charged to the library method that made it, also when it went through Ruby's reflective methods.

Each write is a line `refuted: H_lib_ivar_frame: Class @name written by file:line (Owner#method) (n times)`, and `--fail` counts it. A write by a method that Rails generates for a model (an attribute, association, or relation method) is named `H_rails_generated` instead, since it stands on a contract of Rails and not on every library. Two writes are the hypothesis's own exceptions and get a `modeled:` line that `--fail` does not count: Action View giving a view its controller's variables, and the reset of a controller's variables between the requests of a controller test. The JSON rows are `{"written": {"hypothesis", "subject", "by", "count"}}` and `{"modeled": {"reason", "subject", "by", "count"}}`.

`--ivars` traces every call and return while a watched object is about, so a run takes several times as long. Use it for a check of the hypothesis, not on every run.

## What is watched

A method is watched when its class body is in a folder or a file the `Steepfile` checks (`check "lib"`, `check "lib/shop/cart.rb"`), a signature folder (`signature "sig"`) declares it, and it is written in Ruby. Without a `Steepfile`, the folders are `lib` and `sig`. A method marked `%a{rbs:test:skip}` in its signature is left alone.

With rbs 4.3, the unreleased version of sigtap accepts a `nil` return when the method or the matching overload has the `%a{implicitly-returns-nil}` annotation.
For example, a method declared to return `String` can return `nil` with this annotation. Without it, sigtap reports the mismatch.

A class made with no body (`Tag = Data.define(:name) do ... end`, `Struct.new`, `Class.new`) is watched when the body of the class around it ends.

The report says what the signatures describe and sigtap did not look at:

```
not watched: 4 methods run in C (attr_reader and its like, members of a Data or a Struct)
not watched: 2 methods have a parameter with no name
not watched: 1 class with signatures was not loaded
not watched: 1 class has no class body in the checked code (a class of a library or of Ruby that the signatures describe)
5 findings: 21 methods of 3 classes watched in 1 process, 18 calls, each checked
```

The last of these lines is about signatures the project wrote for code that is not its own, such as a stub of a library's class in `sig-deps`. sigtap does not check those against the library.

A process that could not start watching has a line too, with the error that stopped it:

```
not watched: 1 process: Gem::ConflictError: Unable to activate rbs-4.2.0, because prism-1.5.3 conflicts with prism (>= 1.6.0)
```

sigtap loads rbs inside the watched process, so the process must be able to load it. The process of this line was a test started without `bundle exec`: it had loaded the prism that comes with Ruby before sigtap asked for the rbs of the bundle. The last line does not count such a process, and `--fail` takes the line for a reason to fail: a run that saw nothing has shown nothing.

When a child process runs `ruby -r` through a shell, Ruby can load a checked file before sigtap starts.
The report names the first such file and `--fail` exits with 1 even if sigtap watched later calls.
An exit handler registered by a preloaded file may run after sigtap writes its report.
If it opens a class or calls a Ruby method in a checked file then, sigtap reports the missed code and `--fail` also fails.
Run `sigtap run -- ruby -r./helper test.rb` directly or move the `require` into the script to watch those calls.

`--methods` names each of them, and each method that was watched:

```
watched (2 calls): Edges::Tag#shout
not watched: Edges::Box#content: runs in C
not watched: Edges::Ghost: was not loaded
```

A `not watched:` line with a name and an error is something that went wrong while sigtap looked: signatures that do not load are one such line, and then nothing is watched. The code runs on either way.

## Limits

- **A method Ruby does not run as Ruby code is not watched.** `attr_reader`, `attr_writer`, and the members of a `Data` or a `Struct` are such methods. So is a method whose parameters have no name (`*`, `**`, `...`, a destructured parameter). The report counts them, and `--methods` names them.
- **A block is not seen.** sigtap checks the arguments and the return value of a call, and not what the method yields or what the block returns.
- **Collection snapshots are bounded.** Before a call, sigtap saves the elements of plain Array arguments and the values of plain Hash arguments. It follows nested arrays and hashes up to eight levels, with a shared budget of 400 elements across the call. A top-level collection that exceeds the remaining budget gets a shallow copy. Changes inside deeper or larger collections can still affect the check, as can changes to hash keys, subclasses and objects with singleton methods.
- **A nil in an optional parameter may be the default.** A trace sees a parameter after its default is in. When the default is written as a value that is never nil (`loud: false`), a nil there is the caller's and is checked. Otherwise (`greeting = nil`, `limit = default_limit`) a nil is taken as "not given".
- **A nil after a throw is not checked.** A method that leaves by `raise` or `throw` returns nil to a trace. sigtap counts each raise and each rescue clause that takes one, so it tells a raise that ends the call from a nil the method returned after a rescue of its own. Ruby tells a trace nothing of a `throw` or a `catch`: when a throw happened while the method ran and it returned nil, sigtap checks its arguments only. The same holds after a raise that C code took with no rescue clause, or that an `ensure` ended with a `return`.
- **A shape is classes, and a type can say more.** Two calls with the same classes are one shape, and sigtap checks the first. A Symbol, `true`, and `false` count by value, so `:asc | :desc` is checked for each symbol that arrives. A type that tells other values of one class apart (`1 | 2`, a tuple, a record) is checked with the first value only, as long as that value keeps the signature: a break by a later value of the same classes is not seen, so which of those breaks a report holds depends on the order of the calls. `--sample all` checks every call.
- **Sampling can miss a break.** A method is let go after 10,000 calls in a row that repeat a shape, and is not seen again in that process: a break that comes later is not in the report, and a number of calls stops there. The last line of the report says how many methods were let go, and each line of such a method says `before it was let go`. `--sample shapes` never lets a method go.
- **A process that ends with `exit!`, or that a KILL ends, writes nothing.** A process that a TERM or an interrupt ends writes what it saw as it ends.
- **A TERM for the whole process group reaches the command twice:** once from its sender, and once from sigtap, which passes on the one it got. GNU `timeout` signals the group, and signals only sigtap with `--foreground`.
- **An exception from outside waits for a check to end.** A timeout, a `Thread#raise`, or a signal that arrives while sigtap checks a call is raised when the check is done, at the return of that call. A check is short, and the exception is never lost.
- **A long list is checked at 100 of its elements, and an Enumerator by its class.** sigtap looks at a list of more than 100 elements in even steps, so a wrong element between two steps is not seen. It never runs an Enumerator to see what it yields, because that would use up what the enumerator reads: `Enumerator[String]` is checked as "an Enumerator".
- sigtap calls RBS::Test's type checker, which is not a public API, so it allows one major version of rbs.

## What it costs

One run of each test suite on a shared machine with the default `--sample shapes:10000`, rbs 4.2.0, Ruby 3.4 (bulldogger: Ruby 4.0). Times move by tens of percent between runs.

| Suite | Plain | With sigtap | Calls seen | RBS::Test, same suite |
| --- | --- | --- | --- | --- |
| branchout (377 tests, 62 watched processes) | 19 s | 40 s | 841,000 in 25,000 shapes | 11 times the plain run |
| bulldogger (196 tests, reads stacks and locals) | 3 s | 4 s | 31,000 in 600 shapes | 60 times the plain run, 5 tests newly fail |
| nukadoko, Ruby engine (290 tests, 19 watched processes) | 38 s | 63 s | 925,000 in 19,000 shapes | 4 times the plain run, 6 tests newly fail |

No test fails under sigtap that passes without it. The RBS::Test column is RBS::Test's own hooks with a collector that records and does not raise, and no sampling, measured on an earlier commit of each suite against a plain run of its own. What sigtap misses there: the methods Ruby runs in C, and breaks that sampling let go.

The policy sets the price. One more run of two of the suites under each policy, on Ruby 3.4:

| Suite | `shapes:10000` | `shapes` | `all` |
| --- | --- | --- | --- |
| branchout | 40 s | 42 s | 70 s |
| nukadoko, Ruby engine | 63 s | 72 s | 104 s |

The three policies reported the same findings for each suite: none for branchout, and four for nukadoko. In the branchout run, `shapes:10000` let 10 methods go and saw 841,000 calls of 1,010,000.

`sigtap run` loads the signatures once, before the command starts, and writes what a watched process needs of them into one file of the run's folder. A watched process reads that file when its first class body ends, and no signature file. For a project with 65 classes in its signatures, measured apart on Ruby 3.4: the load took 0.8 s once, and a process took 0.2 s to load rbs and read the file. When each process loaded the signatures itself, it took 0.7 s in each.

## License

MIT

---

[Japanese](README.ja.md)
