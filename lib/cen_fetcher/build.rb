# frozen_string_literal: true

require "date"
require "digest/md5"
require "relaton/cen"

module CenFetcher
  # Crawls the portal catalogue into data/*.yaml, one file per document.
  #
  # All per-page parsing is Relaton::Cen::Scraper.parse_page, reached through
  # Relaton::Cen::Hit#item. The fetcher only enumerates, paces, persists and
  # warns-and-skips a page that fails to build an item — never fatal to the
  # crawl.
  module Build
    DEFAULT_DELAY = 0.5
    DEFAULT_WORKERS = 4

    # `Scraper.parse_page(hit)` fetches the detail page through
    # `hit.hit_collection.agent`, so that is all the hit collection has to
    # expose. One instance, built on a worker's agent, serves its hits.
    class Collection
      attr_reader :agent

      def initialize(agent)
        @agent = agent
      end
    end

    module_function

    # @param store [YamlStore]
    # @param client [Search::Client, nil] opened here when nil
    # @param delay [Float] seconds between portal requests
    # @param limit [Integer, nil] crawl at most this many documents (partial)
    # @param committees [Array<String>, nil] crawl only these TC_CODE_LIST ids
    # @param prune [Boolean] delete data files this run did not write, only
    #   after a complete crawl that saw >= 90% of the existing corpus
    # @param workers [Integer] detail page workers (the portal tolerates a
    #   handful of concurrent requests; 8 at once answers HTTP 500)
    # @param resume [Boolean] skip documents whose stored record was fetched
    #   today (restart an interrupted crawl without re-fetching its pages)
    # @return [Integer] the number of files written
    def run(store:, client: nil, delay: DEFAULT_DELAY, limit: nil,
            committees: nil, prune: false, workers: DEFAULT_WORKERS,
            resume: false)
      client ||= Search::Client.new
      client.open
      rows = Enumerate.rows(client, delay: delay, committees: committees)
      rows = rows.first(limit) if limit

      slugs = slugs_for(rows)
      written = 0
      processed = 0
      seen = {}
      mutex = Mutex.new

      queue = Queue.new
      rows.each_with_index { |row, i| queue << [row, slugs[i]] }
      workers.times { queue << :stop }

      threads = Array.new(workers) do
        Thread.new do
          agent = new_agent
          collection = Collection.new(agent)
          loop do
            item = queue.pop
            break if item == :stop

            row, slug = item
            begin
              if resume && fetched_today?(store, slug)
                mutex.synchronize do
                  processed += 1
                  seen[slug] = true
                  progress(processed, total: rows.size)
                end
                next
              end

              did_write = write_row(store, row, slug, collection)
              mutex.synchronize do
                processed += 1
                seen[slug] = true
                written += 1 if did_write
                progress(processed, total: rows.size)
              end
            rescue StandardError => e
              # The slug still counts as seen: a transient failure must not
              # let prune delete the document's stored record.
              mutex.synchronize do
                processed += 1
                seen[slug] = true
                progress(processed, total: rows.size)
              end
              warn "Error processing #{row.code} (#{row.url}): " \
                   "#{e.class}: #{e.message}"
            ensure
              sleep delay
            end
          end
        end
      end
      threads.each(&:join)

      prune(store, seen) if prune && limit.nil? && committees.nil?
      warn "crawled #{processed} documents, wrote #{written}"
      written
    end

    def new_agent
      Relaton::Core::HttpAgent.new.tap do |a|
        a.user_agent_alias = "Mac Safari"
        a.open_timeout = 30
        a.read_timeout = 120
      end
    end

    # A progress line every 500 documents, so a multi-hour crawl's log says
    # where it stands.
    def progress(processed, total:)
      warn "progress #{processed}/#{total}" if (processed % 500).zero?
    end

    # A document whose stored record was fetched today: a resumed crawl
    # skips it rather than paying for its detail page again.
    def fetched_today?(store, slug)
      raw = store.read_raw(slug)
      raw && raw[/^fetched: ['\"]?([^'\"\n]+)['\"]?\s*$/, 1] == Date.today.to_s
    end

    # @return [Boolean] true when the data file was written
    def write_row(store, row, slug, collection)
      hit = Relaton::Cen::Hit.new({ code: row.code, url: row.url }, collection)
      item = fetch_item(hit, row)
      return false unless item

      yaml = item.to_yaml
      return false if unchanged?(store, slug, yaml)

      store.write(slug, yaml)
      true
    end

    FETCH_ATTEMPTS = 3

    # The detail page fetch, retried when the portal answers an HTTP error
    # (a burst of concurrent workers gets the occasional HTTP 500). A page
    # that cannot be built at all — the scraper's own error — is not
    # retried; the caller warns and skips it.
    def fetch_item(hit, row, attempts: FETCH_ATTEMPTS)
      n = 0
      begin
        n += 1
        hit.item
      rescue Relaton::Core::HttpError => e
        raise if n >= attempts

        warn "#{e.message} on #{row.code}, retry #{n}"
        sleep(2**n)
        retry
      end
    end

    # A record whose serialization is unchanged (the `fetched:` date is the
    # one thing a re-scrape always moves) is left alone, so a daily crawl
    # commits only real changes.
    def unchanged?(store, slug, yaml)
      old = store.read_raw(slug)
      return false unless old

      strip_fetched(old) == strip_fetched(yaml)
    end

    def strip_fetched(yaml)
      yaml.sub(/^fetched:.*\n/, "")
    end

    # A stable file name for a printed designation:
    #   "EN 13306:2017"       -> "en-13306-2017"
    #   "EN 285:2015+A1:2021" -> "en-285-2015-plus-a1-2021"
    # The `+` becomes `-plus-` so a consolidated identifier cannot collide
    # with the `/A1` amendment of the same base document.
    def slug_for(code)
      code.to_s.downcase
          .gsub("+", "-plus-")
          .gsub(/[^a-z0-9]+/, "-")
          .gsub(/\A-+|-+\z/, "")
    end

    # One slug per row. Two different printed codes can still normalize to
    # the same slug; those get a deterministic digest suffix so neither file
    # overwrites the other.
    def slugs_for(rows)
      slugs = rows.map { |row| slug_for(row.code) }
      counts = slugs.tally
      rows.each_with_index.map do |row, i|
        slug = slugs[i]
        counts[slug] > 1 ? "#{slug}-#{Digest::MD5.hexdigest(row.code)[0, 6]}" : slug
      end
    end

    # Delete the files of documents this run did not see. Runs only after a
    # complete enumeration, and only when the crawl saw at least 90% of the
    # existing corpus — a crawl that stopped early leaves data/ as it was.
    def prune(store, seen)
      existing = store.names
      return if existing.empty?
      return if seen.size < existing.size * 0.9

      (existing - seen.keys).each do |name|
        warn "prune #{name}"
        store.delete(name)
      end
    end
  end
end
