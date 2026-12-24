# frozen_string_literal: true

require "cen_fetcher"

RSpec.describe "crawler.rb" do
  around do |example|
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        old = ARGV.dup
        ARGV.clear
        begin
          example.run
        ensure
          ARGV.replace(old)
        end
      end
    end
  end

  before do
    %w[index-v2.yaml index-v2.zip index-v1.yaml].each { |f| File.write f, "old" }
    # A source file next to the indexes: a bare `index*` glob deletes it
    # (the relaton-data-bipm bug).
    File.write "index_builder.rb", "# source"
    allow(CenFetcher::Build).to receive(:run).and_return(0)
    allow(CenFetcher::Indexer).to receive(:build)
  end

  def run_crawler
    load File.join(ROOT, "crawler.rb")
  end

  it "removes the old index files before building the new one" do
    expect(CenFetcher::Indexer).to receive(:build) do
      expect(Dir.glob("index-v*")).to be_empty
    end
    run_crawler
  end

  it "keeps non-index files that start with 'index'" do
    run_crawler
    expect(File).to exist("index_builder.rb")
  end

  it "crawls in prune mode, then builds index-v2 over data/" do
    run_crawler
    expect(CenFetcher::Build).to have_received(:run)
      .with(hash_including(committees: nil, prune: true))
    expect(CenFetcher::Indexer).to have_received(:build)
      .with(data_dir: "data", index_file: "index-v2.yaml")
  end

  it "restricts the crawl to one committee with --committee" do
    ARGV.replace(["--committee", "1257357"])
    run_crawler
    expect(CenFetcher::Build).to have_received(:run)
      .with(hash_including(committees: ["1257357"], prune: false))
  end

  it "crawls a bounded part of the catalogue with --limit, without pruning" do
    ARGV.replace(["--limit", "5"])
    run_crawler
    expect(CenFetcher::Build).to have_received(:run)
      .with(hash_including(limit: 5, prune: false))
  end

  it "passes the crash-recovery switches through" do
    ARGV.replace(["--skip-existing", "--rows-file", "rows.json"])
    run_crawler
    expect(CenFetcher::Build).to have_received(:run)
      .with(hash_including(skip_existing: true, rows_file: "rows.json"))
  end

  it "rebuilds only the index with --reindex" do
    ARGV.replace(["--reindex"])
    run_crawler
    expect(CenFetcher::Build).not_to have_received(:run)
    expect(CenFetcher::Indexer).to have_received(:build)
  end
end
