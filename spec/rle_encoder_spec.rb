# frozen_string_literal: true

require_relative "spec_helper"

RSpec.describe RleEncoder do
  subject(:encoder) { described_class.new }

  describe "#encode" do
    context "with an all-zero buffer" do
      let(:buffer) { Array.new(128 * 128, 0) }

      it "returns an empty string (no mask data)" do
        expect(encoder.encode(buffer, 128, 128)).to eq("")
      end
    end

    context "with an all-one buffer" do
      let(:buffer) { Array.new(128 * 128, 1) }

      it "returns a non-empty base64 string" do
        result = encoder.encode(buffer, 128, 128)
        expect(result).not_to be_empty
        # Verify it's valid base64
        expect { result.unpack1("m0") }.not_to raise_error
      end
    end

    context "with a single 1 pixel at the start" do
      let(:buffer) do
        b = Array.new(128 * 128, 0)
        b[0] = 1
        b
      end

      it "encodes correctly" do
        encoded = encoder.encode(buffer, 128, 128)
        expect(encoded).not_to be_empty
      end
    end

    context "with a single 1 pixel at the end" do
      let(:buffer) do
        b = Array.new(128 * 128, 0)
        b[-1] = 1
        b
      end

      it "encodes correctly" do
        encoded = encoder.encode(buffer, 128, 128)
        expect(encoded).not_to be_empty
      end
    end

    context "with alternating 0/1 pattern" do
      let(:buffer) do
        Array.new(128 * 128) { |i| i.even? ? 0 : 1 }
      end

      it "encodes and round-trips correctly" do
        encoded = encoder.encode(buffer, 128, 128)
        expect(encoded).not_to be_empty
        decoded = encoder.decode(encoded, 128, 128)
        expect(decoded).to eq(buffer)
      end
    end
  end

  describe "#decode" do
    context "with an empty string" do
      it "returns all zeros" do
        expect(encoder.decode("", 128, 128)).to eq(Array.new(128 * 128, 0))
      end
    end

    context "with nil" do
      it "returns all zeros" do
        expect(encoder.decode(nil, 128, 128)).to eq(Array.new(128 * 128, 0))
      end
    end
  end

  describe "encode/decode round-trip" do
    shared_examples "round-trips" do |label:, buffer:|
      it "round-trips #{label}" do
        encoded = encoder.encode(buffer, 128, 128)
        decoded = encoder.decode(encoded, 128, 128)
        expect(decoded).to eq(buffer)
      end
    end

    buffer_all_zeros = Array.new(128 * 128, 0)
    it "round-trips all zeros" do
      encoded = encoder.encode(buffer_all_zeros, 128, 128)
      decoded = encoder.decode(encoded, 128, 128)
      expect(decoded).to eq(buffer_all_zeros)
    end

    buffer_all_ones = Array.new(128 * 128, 1)
    it "round-trips all ones" do
      encoded = encoder.encode(buffer_all_ones, 128, 128)
      decoded = encoder.decode(encoded, 128, 128)
      expect(decoded).to eq(buffer_all_ones)
    end

    buffer_half = Array.new(128 * 128) { |i| i < (128 * 128 / 2) ? 0 : 1 }
    it "round-trips half-and-half" do
      encoded = encoder.encode(buffer_half, 128, 128)
      decoded = encoder.decode(encoded, 128, 128)
      expect(decoded).to eq(buffer_half)
    end

    buffer_checkerboard = Array.new(128 * 128) { |i| (i + (i / 128).to_i).even? ? 1 : 0 }
    it "round-trips checkerboard" do
      encoded = encoder.encode(buffer_checkerboard, 128, 128)
      decoded = encoder.decode(encoded, 128, 128)
      expect(decoded).to eq(buffer_checkerboard)
    end
  end

  describe "error handling" do
    it "raises error for excessively long runs" do
      # First run (33,000 zeros) exceeds MAX_RUN_LENGTH (32,767)
      buffer = [0] * 33_000 + [1] * 7_000
      expect { encoder.encode(buffer, 200, 200) }.to raise_error(ArgumentError, /exceeds maximum/)
    end

    it "raises error when RLE data exceeds tile size" do
      # 128 zeros + 128 ones → explicit runs sum to 256, exceeding a 10x10 tile
      buffer = [0] * 128 + [1] * 128 + [0] * (128 * 128 - 256)
      rle = encoder.encode(buffer, 128, 128)
      expect { encoder.decode(rle, 10, 10) }.to raise_error(ArgumentError, /exceeds tile size/)
    end
  end
end