# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # One way a method was used that its signature does not allow. Two calls
  # that break the same expectation of the same method are one finding;
  # `given` is the shape that broke it, or nil where no single value did.
  # `name` is the parameter of an argument, and `at` is where the method is
  # defined. Where a call came from belongs to the call and not to the
  # finding, so the ledger asks for it call by call.
  Finding = Data.define(
    :method,   #: String
    :kind,     #: String
    :name,     #: String?
    :expected, #: String
    :given,    #: String?
    :at        #: String?
  )
end
