# frozen_string_literal: true

require "spin_out"

puts "version=#{SpinOut::VERSION}"
puts "init_count=#{SpinOut.init_count}"
puts "ascii=#{SpinOut.label("ruby")}"
puts "trimmed=#{SpinOut.label("  spinel  ")}"
puts "unicode=#{SpinOut.label("ルビー ruby")}"
puts "tags=#{SpinOut.join_tags(["ruby", "", "  ", "ルビー", nil, "native"])}"
puts "empty_tags=#{SpinOut.join_tags([])}"

begin
  SpinOut.label("   ")
  puts "blank_error=missed"
rescue ArgumentError => e
  puts "blank_error=#{e.message}"
end

begin
  SpinOut.label(nil)
  puts "nil_error=missed"
rescue ArgumentError => e
  puts "nil_error=#{e.message}"
end
