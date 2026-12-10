# frozen_string_literal: true

# A value that breaks a signature two calls below the line that gave it, and
# two keywords of one type, of which one gets a wrong value.
module Chain
  def self.send_out(parcel) = weigh(parcel)

  def self.weigh(parcel) = parcel.size

  def self.label(parcel, out: $stdout, err: $stderr)
    err.puts("no label") if parcel.empty?
    out.puts(parcel)
  end
end
