#!/usr/bin/env ruby
# frozen_string_literal: true

# Quick test for the luminance-based binarization logic

test_pixels = [
  [0, 0, 0, 'pure black (0,0,0)'],
  [1, 1, 1, 'near-black (1,1,1)'],
  [10, 10, 10, 'dark gray (10,10,10)'],
  [127, 127, 127, 'mid-gray (127,127,127)'],
  [128, 128, 128, 'mid-gray (128,128,128)'],
  [200, 200, 200, 'light gray (200,200,200)'],
  [255, 255, 255, 'pure white (255,255,255)'],
  [0, 0, 255, 'pure blue (0,0,255)'],
  [255, 0, 0, 'pure red (255,0,0)'],
]

puts 'Testing luminance-based binarization:'
puts '======================================'
puts format('%-45s  %-5s  %-5s  %-5s  %-12s  %-8s  %-8s', 'Label', 'R', 'G', 'B', 'brightness', 'revert', 'normal')
puts '-' * 100
test_pixels.each do |r, g, b, label|
  brightness = (0.299 * r + 0.587 * g + 0.114 * b).round
  revert_val = brightness < 128 ? 1 : 0
  normal_val = brightness >= 128 ? 1 : 0
  puts format('%-45s  %-5d  %-5d  %-5d  %-12d  %-8d  %-8d',
    label, r, g, b, brightness, revert_val, normal_val)
end