# Checks lib/ against sig/, which rbs-inline writes from the comments in lib/,
# and sig-deps/, which corrects signatures of Ruby that lib/ calls.
target :lib do
  signature "sig", "sig-deps"
  check "lib"
  library "pathname", "json", "optparse", "fileutils", "tmpdir", "securerandom", "prism", "rbs", "logger", "yaml"

  # Steep reports a node it cannot type as UnexpectedError and skips the rest
  # of that node. The default level is hint, so the check would pass.
  configure_code_diagnostics do |hash|
    hash[Steep::Diagnostic::Ruby::UnexpectedError] = :error
  end
end
