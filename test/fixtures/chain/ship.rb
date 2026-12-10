# frozen_string_literal: true

# A script beside the checked code, as a test is.
require "stringio"
require_relative "lib/chain"

Chain.send_out([1, 2])
[3].each { Chain.send_out([_1]) }
Chain.label("book", err: StringIO.new)
