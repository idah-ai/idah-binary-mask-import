# frozen_string_literal: true

require "bundler/setup"
require "webmock/rspec"

# Load library code
require_relative "../lib/rle_encoder"
require_relative "../lib/mask_encoder"
require_relative "../lib/idah_client"

RSpec.configure do |config|
  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.disable_monkey_patching!
  config.order = :random
  Kernel.srand config.seed
end

# Helper: build a binary mask PNG (128x128 default) on the fly.
# Rows listed in +black_rows+ are set to BLACK, all others to WHITE.
def make_test_png(width: 128, height: 128, black_rows: [])
  img = ChunkyPNG::Image.new(width, height, ChunkyPNG::Color::WHITE)
  black_rows.each do |y|
    width.times { |x| img[x, y] = ChunkyPNG::Color::BLACK }
  end
  img.to_blob
end

# Helper: build a 2x2 test PNG for unit tests.
# +pixels+ is a flat array of [r, g, b, r, g, b, ...] values.
def make_small_png(pixels)
  w = 2
  h = 2
  img = ChunkyPNG::Image.new(w, h)
  h.times do |y|
    w.times do |x|
      idx = (y * w + x) * 3
      img[x, y] = ChunkyPNG::Color.rgb(pixels[idx], pixels[idx + 1], pixels[idx + 2])
    end
  end
  img.to_blob
end