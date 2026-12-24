# frozen_string_literal: true

module CenFetcher
  # Enumerates the CEN/CENELEC catalogue through the portal search.
  #
  # A search returns at most 1000 rows and the page says so when it
  # truncates ("Your search returned more than 1000 rows. Only the first
  # 1000 are displayed."). A truncating scope is split with another facet of
  # the same search form and the parts re-queried:
  #
  #   1. the committee (`TC_CODE_LIST`) — one query per committee option;
  #   2. the deliverable type (`HEAD_LIST`: CWA, EN, HD, TR, TS) — for the
  #      committees whose whole result truncates;
  #   3. the printed-reference prefix — `STAND_REF` is a SQL LIKE pattern:
  #      the family token before the number (`"EN "`, `"EN IEC "`, `"prEN "`)
  #      followed by the first digit of the number (`"EN 6%"`), narrowed a
  #      digit at a time (`"EN 60%"`, …) while a part still truncates.
  #
  # Rows are de-duplicated by printed code: partitions overlap (the search
  # is a substring match) and that is harmless.
  module Enumerate
    DIGITS = %w[0 1 2 3 4 5 6 7 8 9].freeze

    module_function

    # @param client [Search::Client]
    # @param delay [Float] seconds between searches
    # @param committees [Array<String>, nil] restrict to these TC_CODE_LIST ids
    # @return [Array<Search::Row>] every catalogue row, de-duplicated by code
    def rows(client, delay: 0.5, committees: nil)
      seen = {}
      out = []
      # The committee select lists 49 committees twice (same value, same
      # label); one query per distinct value is enough.
      list = committees || client.committees.map(&:first).uniq
      list.each do |tc|
        each_scope(client, { "TC_CODE_LIST" => tc }, "%", delay).each do |row|
          next if seen[row.code]

          seen[row.code] = true
          out << row
        end
      end
      out
    end

    # The rows for one query scope, split further when the search truncates.
    def each_scope(client, facets, ref, delay)
      res = client.search(ref, **facets)
      return res.rows unless res.truncated?

      splits(client, facets, ref, res).flat_map do |(facets2, ref2)|
        sleep delay
        each_scope(client, facets2, ref2, delay)
      end
    end

    # The sub-queries a truncating scope is split into.
    #
    # @return [Array<Array(Hash, String)>] [facets, ref] pairs
    def splits(client, facets, ref, res)
      unless facets.key?("HEAD_LIST")
        return client.heads.map do |head, _label|
          [facets.merge("HEAD_LIST" => head), ref]
        end
      end

      patterns = if ref == "%"
                   family_tokens(res.rows).flat_map do |token|
                     DIGITS.map { |d| "#{token}#{d}%" }
                   end
                 else
                   base = ref.delete_suffix("%")
                   DIGITS.map { |d| "#{base}#{d}%" }
                 end
      patterns -= [ref]
      if patterns.empty?
        raise "cannot split truncating search #{facets.inspect} #{ref.inspect}"
      end

      patterns.map { |pattern| [facets, pattern] }
    end

    # The family token of each code before its number, and the token's
    # word-truncations: "EN 13306:2017" -> ["EN "],
    # "prEN IEC 60335-2-1" -> ["prEN IEC ", "prEN "]. The truncations catch
    # the short forms sharing a leading word (`prEN 50416` beside the
    # `prEN IEC …` codes the first 1000 rows may only show).
    def family_tokens(rows)
      rows.flat_map do |row|
        token = family_token(row.code)
        token ? truncations(token) : []
      end.uniq
    end

    def family_token(code)
      i = code.index(/\d/)
      i ? code[0, i] : nil
    end

    def truncations(token)
      words = token.split(" ")
      (1..words.length).map { |n| "#{words[0, n].join(' ')} " }
    end
  end
end
