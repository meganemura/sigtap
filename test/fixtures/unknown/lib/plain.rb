# frozen_string_literal: true

# A class whose signature names a type that does not exist, beside one whose signature is whole.
class Broken
  def fix(part) = part
end

module Plain
  def self.twice(text) = text * 2
end

Broken.new.fix(1)
puts Plain.twice(2)
