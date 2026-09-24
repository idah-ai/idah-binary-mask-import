# frozen_string_literal: true

require_relative "spec_helper"

# Direct unit tests for the luminance-based binarization logic used in
# MaskEncoder#extract_tile.  These mirror the manual verification
# originally in test_luminance.rb but run as proper RSpec specs.
RSpec.describe "luminance binarization" do
  # The exact luminance formula used in MaskEncoder#extract_tile
  def brightness(r, g, b)
    (0.299 * r + 0.587 * g + 0.114 * b).round
  end

  # Simulates the revert mode (black = mask)
  def revert_value(r, g, b)
    brightness(r, g, b) < 128 ? 1 : 0
  end

  # Simulates the normal mode (white = mask)
  def normal_value(r, g, b)
    brightness(r, g, b) >= 128 ? 1 : 0
  end

  # ── Brightness calculation ───────────────────────────────────────

  describe "brightness calculation" do
    it "computes 0 for pure black" do
      expect(brightness(0, 0, 0)).to eq(0)
    end

    it "computes 255 for pure white" do
      expect(brightness(255, 255, 255)).to eq(255)
    end

    it "computes ~29 for pure blue (0,0,255)" do
      expect(brightness(0, 0, 255)).to eq(29)
    end

    it "computes ~76 for pure red (255,0,0)" do
      expect(brightness(255, 0, 0)).to eq(76)
    end

    it "computes ~150 for pure green (0,255,0)" do
      expect(brightness(0, 255, 0)).to eq(150)
    end

    it "rounds to the nearest integer" do
      # (0.299*1 + 0.587*1 + 0.114*1).round = 1.0.round = 1
      expect(brightness(1, 1, 1)).to eq(1)
    end

    it "handles mid-gray at 127" do
      # (0.299*127 + 0.587*127 + 0.114*127).round = 127.0.round = 127
      expect(brightness(127, 127, 127)).to eq(127)
    end

    it "handles mid-gray at 128" do
      expect(brightness(128, 128, 128)).to eq(128)
    end
  end

  # ── Threshold: revert mode (black = mask) ────────────────────────

  describe "revert mode (black=foreground)" do
    it "classifies pure black as mask (1)" do
      expect(revert_value(0, 0, 0)).to eq(1)
    end

    it "classifies near-black as mask (1)" do
      expect(revert_value(1, 1, 1)).to eq(1)
    end

    it "classifies dark gray as mask (1)" do
      expect(revert_value(10, 10, 10)).to eq(1)
    end

    it "classifies mid-gray 127 as mask (1)" do
      expect(revert_value(127, 127, 127)).to eq(1)
    end

    it "classifies mid-gray 128 as background (0)" do
      expect(revert_value(128, 128, 128)).to eq(0)
    end

    it "classifies light gray as background (0)" do
      expect(revert_value(200, 200, 200)).to eq(0)
    end

    it "classifies pure white as background (0)" do
      expect(revert_value(255, 255, 255)).to eq(0)
    end

    it "classifies dark blue as mask (1)" do
      expect(revert_value(0, 0, 255)).to eq(1)
    end

    it "classifies pure red as mask (1)" do
      expect(revert_value(255, 0, 0)).to eq(1)
    end

    it "classifies pure green as background (0)" do
      expect(revert_value(0, 255, 0)).to eq(0)
    end
  end

  # ── Threshold: normal mode (white = mask) ────────────────────────

  describe "normal mode (white=foreground)" do
    it "classifies pure black as background (0)" do
      expect(normal_value(0, 0, 0)).to eq(0)
    end

    it "classifies near-black as background (0)" do
      expect(normal_value(1, 1, 1)).to eq(0)
    end

    it "classifies dark gray as background (0)" do
      expect(normal_value(10, 10, 10)).to eq(0)
    end

    it "classifies mid-gray 127 as background (0)" do
      expect(normal_value(127, 127, 127)).to eq(0)
    end

    it "classifies mid-gray 128 as mask (1)" do
      expect(normal_value(128, 128, 128)).to eq(1)
    end

    it "classifies light gray as mask (1)" do
      expect(normal_value(200, 200, 200)).to eq(1)
    end

    it "classifies pure white as mask (1)" do
      expect(normal_value(255, 255, 255)).to eq(1)
    end

    it "classifies dark blue as background (0)" do
      expect(normal_value(0, 0, 255)).to eq(0)
    end

    it "classifies pure red as background (0)" do
      expect(normal_value(255, 0, 0)).to eq(0)
    end

    it "classifies pure green as mask (1)" do
      expect(normal_value(0, 255, 0)).to eq(1)
    end
  end

  # ── Boundary at brightness=128 ───────────────────────────────────

  describe "128 boundary" do
    it "brightness 127 is black-side (revert=1, normal=0)" do
      expect(revert_value(127, 127, 127)).to eq(1)
      expect(normal_value(127, 127, 127)).to eq(0)
    end

    it "brightness 128 is white-side (revert=0, normal=1)" do
      expect(revert_value(128, 128, 128)).to eq(0)
      expect(normal_value(128, 128, 128)).to eq(1)
    end
  end
end