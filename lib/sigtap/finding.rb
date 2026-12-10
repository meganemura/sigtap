# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # One way a method was used that its signature does not allow. Two calls
  # that break the same expectation of the same method are one finding;
  # `given` is the shape that broke it, or nil where no single value did.
  # `name` is the parameter of an argument. `at` is where the method is
  # defined, `from` the line that called it, and `entered` the first line
  # outside the checked code on the way there, when `from` is checked code.
  Finding = Data.define(
    :method,   #: String
    :kind,     #: String
    :name,     #: String?
    :expected, #: String
    :given,    #: String?
    :at,       #: String?
    :from,     #: String?
    :entered   #: String?
  )
end
