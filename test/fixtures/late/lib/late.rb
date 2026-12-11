# frozen_string_literal: true

# A method that is called while something outside the call wants the
# program to stop: another thread, or a signal.
module Late
  class Stop < StandardError; end

  def self.step(count) = count + 1

  # The exception that stops the calls goes through this method on its way out.
  def self.steps(deadline)
    count = 0
    count = step(count) while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
    count
  end
end
