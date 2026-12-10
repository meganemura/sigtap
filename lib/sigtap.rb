# frozen_string_literal: true
# rbs_inline: enabled

# Watches real calls against a project's RBS signatures and reports the calls
# that do not fit, without changing what the watched code does. The type
# check itself is RBS::Test's; sigtap decides which calls to check, keeps
# the process running when one does not fit, and writes what it saw down.
module Sigtap
end

require_relative "sigtap/version"
require_relative "sigtap/steepfile"
require_relative "sigtap/defaults"
require_relative "sigtap/config"
require_relative "sigtap/shape"
require_relative "sigtap/finding"
require_relative "sigtap/ledger"
require_relative "sigtap/sampling"
require_relative "sigtap/narrowing"
require_relative "sigtap/untyped"
require_relative "sigtap/report"
