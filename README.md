# sigtap

Check real calls against your RBS signatures while the code runs to its end.

sigtap drives [RBS::Test](https://github.com/ruby/rbs/blob/master/docs/sigs.md), the runtime checker that comes with rbs, and changes three things:

- **It never stops the code.** RBS::Test raises at the first call that breaks a signature. sigtap records the break and lets the call return, so one run shows every break.
- **It reports each break once.** Calls that break the same expectation of the same method are one line, with the shapes that broke it and never a value.
- **It samples.** A check costs far more than the call it checks. sigtap checks a call only when its shape (the classes of its arguments and of what it returned) is new for the method, and takes its wrapper off a method that has gone quiet.

It reads the signature folders, the checked folders, and the libraries from the project's `Steepfile`, so there is nothing to configure in a project that already runs Steep.

## Getting started

```ruby
# Gemfile
gem "sigtap", group: :test, require: false
```

```console
$ bundle exec sigtap run -- bundle exec rake test
...
Shop::Cart#add: argument expected ::Integer, given Float (1 check)
Shop::Cart#total: return expected ::Integer, given Float (1 check)
Shop::Pricing.discount: argument expected ::String, given nil (1 check)
Shop::Pricing.label: return expected ::String, given nil (1 check)
4 findings: 3 classes watched in 1 process, 9 of 13 calls checked, 0 methods released
```

The command runs as it always does, and its exit status is the status of `sigtap run`. The report follows its output. Each line is a question for the reader: is the code wrong, or the signature?

sigtap watches every Ruby process the command starts, and adds up what each one saw.

## Commands

- `sigtap run [options] -- COMMAND...` runs COMMAND with watching on and prints the report.
  - `--sample POLICY`: `shapes:N` checks a call only when its shape is new for the method, and lets the method go after N calls in a row that repeat a shape. `shapes:0` never lets go. `all` checks every call. The default is `shapes:100`.
  - `--skip NAMES`: classes and methods to leave alone, separated by commas: `Shop::Cart,Shop::Cart#add,Shop::Pricing.discount`.
  - `--fail`: exit 1 when the command passed and the report is not empty.
  - `--json`: print the report as JSON lines.
  - `--dir DIR`: keep the file each process wrote in DIR.
- `sigtap report DIR [--json]` prints the report of a folder that `run --dir` left. It exits 1 when the report is not empty.

## What is watched

A class is watched when its body is in a folder the `Steepfile` checks (`check "lib"`) and a signature folder (`signature "sig"`) declares it. Without a `Steepfile`, that is `lib` and `sig`.

A `not watched:` line names what sigtap could not look at, and why. The code runs on either way.

- Signatures that do not load. Nothing is watched.
- A class that defines its own `name` method. RBS::Test asks a class for its name.

## Limits

- **A wrapper is one more frame on the stack.** RBS::Test wraps a method in a method of the same name. Code that reads its caller (`caller_locations(1, 1)`) sees the wrapper. Leave such a method alone with `--skip`, or mark it `%a{rbs:test:skip}` in the signature.
- **Sampling can miss a break.** A method that is let go is not seen again in that process. `--sample all` sees every call, at RBS::Test's full cost.
- **A process that ends with `exit!`, or is killed, writes nothing.**
- sigtap follows RBS::Test's tester and hook, which are not a public API, so it allows one major version of rbs.

## What it costs

One run of each test suite, Ruby 3.4, rbs 4.2.0, on a shared machine. Times move by tens of percent between runs.

| Suite | Plain | RBS::Test | sigtap | Findings: RBS::Test, sigtap |
| --- | --- | --- | --- | --- |
| branchout (377 tests, 62 watched processes) | 36 s | 403 s | 97 s | 32, 29 |
| bulldogger (196 tests, Ruby 4.0) | 5 s | 325 s | 38 s | 13, 9 |

The RBS::Test column is a collector that records and does not raise, with RBS::Test's own hooks and no sampling. Each watched process still pays to load the signatures, about 0.8 s here.

## License

MIT

[Japanese](README.ja.md)
