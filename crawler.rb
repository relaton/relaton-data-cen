#!/usr/bin/env ruby
# frozen_string_literal: true

# Crawler entry point. relaton/support's shared crawler.yml runs
# `bundle exec ruby crawler.rb`, then zips every changed index*.yaml and
# commits data/ with the yaml and zip. Nothing is zipped here.
#
# Walks the CEN/CENELEC portal (standards.cencenelec.eu, Oracle APEX
# application 205 page 105) by partitioning its search on the form's own
# facets — a search returns at most 1000 rows — and writes data/*.yaml and
# index-v2.yaml.
#
#   --limit N         crawl at most N documents this run (a partial crawl)
#   --committee ID    crawl only one TC_CODE_LIST committee value
#   --delay SECONDS   pause between portal requests (default 0.5)
#   --workers N       concurrent detail-page workers (default 4)
#   --resume          skip documents already fetched today (restart a crawl)
#   --skip-existing   skip documents whose data file exists (crash recovery)
#   --rows-file PATH  cache the enumerated rows in a JSON file
#   --reindex         skip the crawl, rebuild index-v2.yaml over data/

require "bundler/setup"
require "fileutils"
require "optparse"
$LOAD_PATH.unshift File.expand_path("lib", __dir__)
require "cen_fetcher"

# Narrower than `index*`, which would also match a Ruby source named index*.rb
# next to this file -- relaton-data-bipm hit that bug. spec/crawler_spec.rb
# guards it.
FileUtils.rm Dir.glob("index-v*.{yaml,zip}")

options = { delay: CenFetcher::Build::DEFAULT_DELAY,
            workers: CenFetcher::Build::DEFAULT_WORKERS,
            limit: nil, committee: nil, reindex: false, resume: false,
            skip_existing: false, rows_file: nil }
OptionParser.new do |o|
  o.on("--limit N", Integer) { |n| options[:limit] = n }
  o.on("--committee ID") { |v| options[:committee] = v }
  o.on("--delay SECONDS", Float) { |v| options[:delay] = v }
  o.on("--workers N", Integer) { |n| options[:workers] = n }
  o.on("--resume") { options[:resume] = true }
  o.on("--skip-existing") { options[:skip_existing] = true }
  o.on("--rows-file PATH") { |v| options[:rows_file] = v }
  o.on("--reindex") { options[:reindex] = true }
end.parse!(ARGV)

unless options[:reindex]
  store = CenFetcher::YamlStore.new("data")
  count = CenFetcher::Build.run(
    store: store,
    delay: options[:delay],
    workers: options[:workers],
    limit: options[:limit],
    committees: options[:committee] ? [options[:committee]] : nil,
    prune: options[:limit].nil? && options[:committee].nil?,
    resume: options[:resume],
    skip_existing: options[:skip_existing],
    rows_file: options[:rows_file],
  )
  warn "crawled #{count} documents"
end

CenFetcher::Indexer.build(data_dir: "data", index_file: "index-v2.yaml")
