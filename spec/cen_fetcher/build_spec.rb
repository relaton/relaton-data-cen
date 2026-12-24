# frozen_string_literal: true

require "cen_fetcher"

RSpec.describe CenFetcher::Build do
  describe ".slug_for" do
    it "normalizes a printed designation into a file-safe slug" do
      expect(described_class.slug_for("EN 13306:2017"))
        .to eq "en-13306-2017"
      expect(described_class.slug_for("CEN ISO/TS 21003-7:2019"))
        .to eq "cen-iso-ts-21003-7-2019"
      expect(described_class.slug_for("HD 21.11 S1:1995/A1:2001"))
        .to eq "hd-21-11-s1-1995-a1-2001"
    end

    it "keeps a consolidated identifier apart from the amendment" do
      expect(described_class.slug_for("EN 285:2015+A1:2021"))
        .to eq "en-285-2015-plus-a1-2021"
      expect(described_class.slug_for("EN 285:2015/A1:2021"))
        .to eq "en-285-2015-a1-2021"
    end
  end

  describe ".slugs_for" do
    Row = Struct.new(:code)

    it "suffixes colliding slugs deterministically" do
      x = Row.new("EN 1:2000")
      y = Row.new("EN 1 2000")
      slugs = described_class.slugs_for([x, y])
      expect(slugs[0]).not_to eq slugs[1]
      expect(slugs[0]).to start_with("en-1-2000-")
      expect(slugs[1]).to start_with("en-1-2000-")
      expect(described_class.slugs_for([x])).to eq ["en-1-2000"]
    end
  end

  describe ".strip_fetched" do
    it "drops the fetched date line" do
      yaml = "---\nid: X\nfetched: '2026-12-24'\ntype: standard\n"
      expect(described_class.strip_fetched(yaml))
        .to eq "---\nid: X\ntype: standard\n"
    end
  end
end

RSpec.describe CenFetcher::Enumerate do
  describe ".family_token" do
    it "is the text before the first digit of the designation" do
      expect(described_class.family_token("EN 13306:2017")).to eq "EN "
      expect(described_class.family_token("prEN IEC 60335-2-1"))
        .to eq "prEN IEC "
      expect(described_class.family_token("CEN ISO/TS 21003-7:2019"))
        .to eq "CEN ISO/TS "
      expect(described_class.family_token("no digits")).to be_nil
    end
  end

  describe ".truncations" do
    it "adds the shorter leading-word tokens" do
      expect(described_class.truncations("prEN IEC "))
        .to eq ["prEN ", "prEN IEC "]
      expect(described_class.truncations("EN ")).to eq ["EN "]
    end
  end

  describe ".family_tokens" do
    Row = Struct.new(:code)

    it "collects the unique family tokens and their truncations" do
      rows = [Row.new("EN 13306:2017"), Row.new("EN 285:2015"),
              Row.new("prEN IEC 60335-2-1")]
      expect(described_class.family_tokens(rows))
        .to eq ["EN ", "prEN ", "prEN IEC "]
    end
  end
end
