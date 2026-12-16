# frozen_string_literal: true

require_relative "spec_helper"

RSpec.describe MaskEncoder do
  subject(:encoder) { described_class.new }
  let(:tile_size) { described_class::TILE_SIZE } # 128

  # Helper: decode an RLE tile value into a flat pixel array of TILE_SIZE^2
  def decode_tile(tile_value)
    encoder.instance_variable_get(:@rle_encoder).decode(tile_value, tile_size, tile_size)
  end

  describe "#extract_tile (via encode_to_shapes)" do
    context "with a default encoder (revert: false)" do
      subject(:encoder) { described_class.new(revert: false) }

      it "treats white pixels as mask (1) and black as background (0)" do
        png = make_small_png([255, 255, 255, 255, 255, 255, 0, 0, 0, 0, 0, 0])
        _metadata, shapes = encoder.encode_to_shapes(png)
        decoded = decode_tile(shapes.first[:value][:rle])
        # Only the first tile exists; check its top-left 2x2 corner
        expect(decoded[0]).to eq(1), "top-left (white) should be mask=1"
        expect(decoded[1]).to eq(1), "top-right (white) should be mask=1"
        expect(decoded[tile_size]).to eq(0), "row1-col0 (black) should be background=0"
        expect(decoded[tile_size + 1]).to eq(0), "row1-col1 (black) should be background=0"
      end
    end

    context "with a reverted encoder (revert: true)" do
      subject(:encoder) { described_class.new(revert: true) }

      it "treats black pixels as mask (1) and white as background (0)" do
        png = make_small_png([255, 255, 255, 255, 255, 255, 0, 0, 0, 0, 0, 0])
        _metadata, shapes = encoder.encode_to_shapes(png)
        decoded = decode_tile(shapes.first[:value][:rle])
        expect(decoded[0]).to eq(0), "top-left (white) should be background=0"
        expect(decoded[1]).to eq(0), "top-right (white) should be background=0"
        expect(decoded[tile_size]).to eq(1), "row1-col0 (black) should be mask=1"
        expect(decoded[tile_size + 1]).to eq(1), "row1-col1 (black) should be mask=1"
      end

      it "captures near-black pixels as mask (anti-aliasing tolerance)" do
        png = make_small_png([1, 1, 1, 255, 255, 255, 0, 0, 0, 0, 0, 0])
        _metadata, shapes = encoder.encode_to_shapes(png)
        decoded = decode_tile(shapes.first[:value][:rle])
        expect(decoded[0]).to eq(1), "near-black (1,1,1) should still be mask=1"
      end

      it "captures dark-colored pixels as mask" do
        png = make_small_png([0, 0, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255])
        _metadata, shapes = encoder.encode_to_shapes(png)
        decoded = decode_tile(shapes.first[:value][:rle])
        expect(decoded[0]).to eq(1), "dark blue (0,0,255) should be mask=1"
      end
    end

    context "with a normal encoder" do
      subject(:encoder) { described_class.new(revert: false) }

      it "captures near-white pixels as mask (anti-aliasing tolerance)" do
        png = make_small_png([254, 254, 254, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        _metadata, shapes = encoder.encode_to_shapes(png)
        decoded = decode_tile(shapes.first[:value][:rle])
        expect(decoded[0]).to eq(1), "near-white (254,254,254) should be mask=1"
      end
    end
  end

  describe "#encode_to_shapes" do
    let(:png) { make_test_png(black_rows: [0, 1]) }

    context "with revert: true" do
      subject(:encoder) { described_class.new(revert: true) }

      it "returns metadata and shapes" do
        metadata, shapes = encoder.encode_to_shapes(png)
        expect(metadata).to include(:type, :encoding, :tile_size, :width, :height)
        expect(metadata[:type]).to eq("binary_mask")
        expect(shapes).to be_an(Array)
      end

      it "only includes tiles with data (skips empty tiles)" do
        _metadata, shapes = encoder.encode_to_shapes(png)
        expect(shapes.length).to be > 0
        expect(shapes.length).to be <= 1
      end

      it "produces valid tile keys" do
        _metadata, shapes = encoder.encode_to_shapes(png)
        shapes.each do |shape|
          expect(shape[:key]).to match(/\Atile-\d+x\d+\z/)
          expect(shape[:value]).to have_key(:rle)
          expect(shape[:value][:rle]).not_to be_empty
        end
      end
    end

    context "with revert: false" do
      subject(:encoder) { described_class.new(revert: false) }

      it "returns shapes for white/mask" do
        png_white_mask = make_test_png(black_rows: [0, 1])
        _metadata, shapes = encoder.encode_to_shapes(png_white_mask)
        expect(shapes.length).to be > 0
      end
    end
  end

  describe "edge cases" do
    it "handles a non-square image" do
      non_square = ChunkyPNG::Image.new(256, 128, ChunkyPNG::Color::WHITE).to_blob
      encoder = described_class.new(revert: false)
      _metadata, shapes = encoder.encode_to_shapes(non_square)
      expect(shapes.length).to eq(2)
    end

    it "handles a single-pixel image" do
      tiny = ChunkyPNG::Image.new(1, 1, ChunkyPNG::Color::WHITE).to_blob
      encoder = described_class.new(revert: false)
      _metadata, shapes = encoder.encode_to_shapes(tiny)
      expect(shapes.length).to eq(1)
    end

    it "handles a fully transparent image" do
      rgba_pixels = [0, 0, 0, 0] * (128 * 128)
      img = ChunkyPNG::Image.from_rgba_stream(128, 128, rgba_pixels.pack("C*"))
      encoder = described_class.new(revert: true)
      _metadata, shapes = encoder.encode_to_shapes(img.to_blob)
      expect(shapes.length).to be >= 1
    end
  end
end