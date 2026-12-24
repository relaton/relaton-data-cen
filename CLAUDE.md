# relaton-data-cen

Data repo for `Relaton::Cen`. See README.adoc.

- `crawler.rb` deletes `index-v*.{yaml,zip}` (never `data/`), then calls
  `CenFetcher::Build.run` (the CEN/CENELEC portal,
  https://standards.cencenelec.eu, Oracle APEX application 205 page 105). It
  writes `index-v2.yaml` only; the shared crawler.yml in relaton/support zips
  and commits.
- The portal search returns at most 1000 rows, so `CenFetcher::Enumerate`
  partitions it on the search form's own facets: committee
  (`TC_CODE_LIST`), deliverable type (`HEAD_LIST`), then the printed-reference
  prefix (`STAND_REF` LIKE patterns) where a scope still truncates. A row is
  one result-table line; detail pages are parsed by
  `Relaton::Cen::Scraper.parse_page` through `Relaton::Cen::Hit#item` — do not
  re-implement any page parsing here.
- Rows are de-duplicated by printed code: the portal holds a few duplicate
  records for one designation (e.g. `EN 60598-1:1989` under two FSP_PROJECT
  ids). A code `Pubid::CenCenelec` cannot parse (a draft such as
  `prEN 13306 rev`) is written to `data/` but left out of the index.
- `--limit N`, `--committee ID`, `--delay`, `--workers` are partial-crawl
  switches; `--reindex` rebuilds index-v2.yaml over `data/` alone.
- `check_data.rb [GLOB]` round-trips YAML through `Relaton::Cen::Item`. Read
  files with `encoding: "UTF-8"`, or the string compare fails on non-ASCII.
- `.github/workflows/*.yml` are byte copies of relaton/support Cimas templates;
  `spec/workflows_spec.rb` pins that (skips when `../support` is absent).
- Test: `bundle exec rake` (rspec). The specs never contact the portal.
