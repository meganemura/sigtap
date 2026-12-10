# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # One way a method was used that its signature does not allow. Two calls
  # that break the same expectation of the same method are one finding;
  # `given` is the shape that broke it, or nil where no single value did.
  Finding = Data.define(
    :method,   #: String
    :kind,     #: String
    :expected, #: String
    :given     #: String?
  )
end
