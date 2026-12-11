# frozen_string_literal: true

# A method that is called while something outside the call wants the
# program to stop: another thread, or a signal.
module Late
  class Stop < StandardError; end

  def self.step(count) = count + 1
end
