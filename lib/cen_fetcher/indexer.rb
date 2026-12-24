# frozen_string_literal: true

require "relaton/index"
require "relaton/bib"
require "relaton/cen"

module CenFetcher
  # Builds the index-v2 machine index (structured Pubid::CenCenelec
  # identifier -> file) over data/*.yaml using relaton-index. Mirrors the
  # NEMA DataFetcher's index; the shared crawler workflow zips the yaml into
  # index-v2.zip and commits both.
  module Indexer
    module_function

    def build(data_dir: "data", index_file: "index-v2.yaml")
      idx = Relaton::Index.find_or_create(
        :cen, file: File.basename(index_file),
              pubid_class: ::Pubid::CenCenelec::Identifier,
      )
      base = File.dirname(File.expand_path(index_file))

      Dir[File.join(data_dir, "*.yaml")].sort.each do |f|
        item = Relaton::Cen::Item.from_yaml(File.read(f, encoding: "UTF-8"))
        docid = item.docidentifier.find(&:primary) || item.docidentifier.first
        unless docid
          warn "Error processing #{f}: no docidentifier"
          next
        end
        rel = File.expand_path(f).delete_prefix("#{base}/")
        add_pubid idx, docid.content, rel
      rescue StandardError => e
        warn "Error processing #{f}: #{e.message}"
      end

      idx.save
      idx
    end

    # An unparseable id (a draft code such as `prEN 13306 rev`) is warned
    # about and left out of index-v2, not fatal: the record stays in data/,
    # unindexed, never lost.
    def add_pubid(idx, id, rel)
      pubid = ::Pubid::CenCenelec::Identifier.parse(id.to_s)
      idx.add_or_update pubid, rel
    rescue Pubid::Errors::Error => e
      warn "Error indexing #{id}: #{e.message}"
    end
  end
end
