# frozen_string_literal: true

require "relaton/bib"
require "relaton/cen"

# CenFetcher crawls the CEN/CENELEC catalogue (https://standards.cencenelec.eu,
# an Oracle APEX portal) into Relaton YAML files under data/ — the machine
# index the relaton-data-cen Pages site publishes (relaton#206 shape: manifest
# + shards served by the shared data-deploy workflow).
#
# The CEN gem's Scraper (Relaton::Cen::Scraper) owns all per-page parsing;
# this fetcher only enumerates the catalogue and persists what the Scraper
# builds.
module CenFetcher
  autoload :Search,    "cen_fetcher/search"
  autoload :Enumerate, "cen_fetcher/enumerate"
  autoload :Build,     "cen_fetcher/build"
  autoload :YamlStore, "cen_fetcher/yaml_store"
  autoload :Indexer,   "cen_fetcher/indexer"
end
