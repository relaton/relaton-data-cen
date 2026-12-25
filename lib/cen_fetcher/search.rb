# frozen_string_literal: true

# The portal HTML is decoded with the relaton gem's own decoder: CGI keeps
# class variables and a non-shareable escape table, which raise
# Ractor::IsolationError in a non-main Ractor (relaton#902, relaton#904).
require "uri"
require "relaton/core"
require "relaton/core/escape"

module CenFetcher
  # The CEN/CENELEC portal search client (standards.cencenelec.eu, Oracle
  # APEX application 205, page 105).
  #
  # Mirrors the flow Relaton::Cen::HitCollection#search drives: GET the
  # portal, follow the redirect, read the `wwvFlowForm` controls in document
  # order, fill `STAND_REF` (the form's own value controls are f10 key + f11
  # value pairs; `STAND_REF` is one of them), and POST them to the form's
  # action carrying the session cookie and Referer.
  #
  # A search returns at most 1000 rows — the page warns "Your search returned
  # more than 1000 rows" — so the catalogue is enumerated by partitioning on
  # the form's own facets (the committee `TC_CODE_LIST`, the deliverable type
  # `HEAD_LIST`) and, where a facet alone still truncates, on the printed
  # reference prefix (`ref` is a SQL LIKE pattern: `%` matches any part of
  # the designation).
  module Search
    DOMAIN = "https://standards.cencenelec.eu".freeze
    ALL_STATUSES = %w[S1 S2 S3 S4 S5 S6 S7].freeze
    TRUNCATED_TEXT = "more than 1000 rows".freeze

    # One row of a result table.
    Row = Struct.new(:code, :url, :committee, :status, keyword_init: true)

    # One search result page.
    class Result
      # @return [Array<Row>]
      attr_reader :rows
      # @return [Integer] the result count the page shows (capped at 1000)
      attr_reader :count

      def initialize(rows:, count:, truncated:)
        @rows = rows
        @count = count
        @truncated = truncated
      end

      # @return [Boolean] true when the page says it cut the result at 1000
      def truncated? = @truncated
    end

    # An APEX search session: one GET of the search page, then any number of
    # POSTs from the page the previous POST returned (the result page carries
    # the search form again with refreshed session fields).
    class Client
      attr_reader :agent
      attr_reader :page

      def initialize(agent = nil)
        @agent = agent || new_agent
        @page = nil
        @cookie = nil
        @retries = 3
      end

      # GET the portal, follow the redirect, and load the search page.
      # @return [self]
      def open
        @agent.request_headers = {}
        redirect_page = @agent.get DOMAIN
        redirect_url = redirect_page.body.slice(/(?<=follow the <a href=')#{DOMAIN}[^']+/)
        @page = @agent.get redirect_url
        absorb_cookie @page
        self
      end

      # Run one search.
      #
      # @param ref [String] the STAND_REF value (a LIKE pattern; "%" matches
      #   everything)
      # @param facets [Hash{String => String}] form control id => submitted
      #   value, e.g. "TC_CODE_LIST" => "1257357", "HEAD_LIST" => "EN"
      # @return [Result]
      def search(ref = "%", **facets)
        with_retry do
          open if @page.nil?
          fields = form_fields @page, ref, stringify(facets)
          action = form_action @page
          @agent.request_headers = session_headers @page
          @page = @agent.post action, URI.encode_www_form(fields)
          absorb_cookie @page
          parse_result @page
        end
      end

      # @return [Array<Array(String, String)>] [value, label] of the
      #   committee select's options (`TC_CODE_LIST`)
      def committees = select_options("TC_CODE_LIST")

      # @return [Array<Array(String, String)>] the deliverable type options
      #   (`HEAD_LIST`: CWA, EN, HD, TR, TS)
      def heads = select_options("HEAD_LIST")

      # @return [Array<Array(String, String)>] the ICS options (`ICS_LIST`)
      def ics_list = select_options("ICS_LIST")

      private

      def new_agent
        Relaton::Core::HttpAgent.new.tap do |a|
          a.user_agent_alias = "Mac Safari"
          a.open_timeout = 30
          a.read_timeout = 120
        end
      end

      def stringify(hash)
        hash.transform_keys(&:to_s).transform_values(&:to_s)
      end

      def with_retry
        attempts = 0
        begin
          attempts += 1
          yield
        rescue StandardError => e
          raise unless attempts < @retries

          warn "portal request failed (#{e.class}: #{e.message}), " \
               "retry #{attempts} of #{@retries - 1}"
          sleep(2**attempts)
          @page = nil
          retry
        end
      end

      def absorb_cookie(page)
        cookie = page.response["set-cookie"]
        cookie = cookie.first if cookie.is_a?(Array)
        @cookie = cookie.split(";").first if cookie
      end

      def session_headers(page)
        headers = { "Referer" => page.uri.to_s }
        headers["Cookie"] = @cookie if @cookie
        headers
      end

      def form_action(page)
        m = form_html(page).match(/\baction\s*=\s*"([^"]*)"/i)
        raise "no wwvFlowForm on #{page.uri}" unless m

        URI.join(page.uri.to_s, Relaton::Core::Escape.unescape_html(m[1])).to_s
      end

      def form_html(page)
        m = page.body.match(
          /<form\b[^>]*\bid="wwvFlowForm"[^>]*>.*?<\/form>/mi,
        )
        raise "no wwvFlowForm on #{page.uri}" unless m

        m[0]
      end

      # a form control in document order
      CONTROL_TOKEN = /<input\b[^>]*>|<select\b[^>]*>.*?<\/select>|<textarea\b[^>]*>.*?<\/textarea>/mi

      # The form controls in document order, as [name, value] pairs.
      #
      # `ref` fills the control whose id is STAND_REF; `facets` overrides the
      # named controls.
      #
      # Every status checkbox is sent: the initial search page checks S1..S6
      # (leaving S7 Withdrawn unchecked) and the result page renders them all
      # unchecked, so the S1..S7 values are added after the hidden f20
      # STATUS_CHOICE key when any is missing. The portal lists all statuses
      # either way, but sending the full set keeps the two page states
      # equivalent.
      #
      # The controls are read from the page's HTML text with string scanning
      # rather than XPath: on Ruby 4.0 a Moxml XPath `document_order` over a
      # wide result page leaks a whole document's wrappers (the strong
      # wrapper registry `Context::WEAK_WRAPPERS` is off there), which turns a
      # few hundred searches into gigabytes of live objects.
      def form_fields(page, ref, facets)
        fields = []
        form_html(page).scan(CONTROL_TOKEN) do |token|
          name = html_attr(token, "name")
          next if name.nil? || name.empty?

          id = html_attr(token, "id")
          value = field_value token
          value = facets[id] if id && facets.key?(id)
          value = ref if id == "STAND_REF"
          next if value.nil?

          fields << [name, value]
        end
        complete_statuses fields
        fields
      end

      def complete_statuses(fields)
        i = fields.index { |(name, value)| name == "f20" && value == "STATUS_CHOICE" }
        return unless i

        j = i + 1
        j += 1 while j < fields.length && fields[j][0] == "f21"
        present = fields[(i + 1)...j].map { |(_, value)| value }
        missing = ALL_STATUSES - present
        return if missing.empty?

        fields.insert(j, *missing.map { |status| ["f21", status] })
      end

      # Mirrors Relaton::Cen::HitCollection#field_value, except that a select
      # always submits its first option (the blank placeholder), never the
      # option the page shows as `selected`.
      #
      # The result page renders the previous search's chosen option as
      # `selected` (e.g. the HEAD_LIST value a facet split submitted). Taken
      # from the page, that option would leak into every later search that
      # does not override that facet — after one HEAD_LIST split every
      # unfiltered search would inherit the last HEAD value and silently
      # return its subset. The facets this client sends are always explicit,
      # so the page's selection is never the state we want.
      def field_value(token)
        if token.match?(/\A<select\b/i)
          first = token.match(/<option\b[^>]*>([^<]*)/i)
          return nil unless first

          value = html_attr(first[0], "value")
          value.nil? ? first[1].strip : value
        elsif token.match?(/\A<textarea\b/i)
          token[%r{\A<textarea\b[^>]*>(.*?)</textarea>}mi, 1] || ""
        else
          case html_attr(token, "type").to_s.downcase
          when "checkbox", "radio"
            token.match?(/\bchecked\b/i) ? (html_attr(token, "value") || "on") : nil
          when "submit", "button", "image", "reset", "file" then nil
          else html_attr(token, "value") || ""
          end
        end
      end

      def select_options(id)
        select = @page.body[/<select\b[^>]*\bid="#{Regexp.escape(id)}"[^>]*>.*?<\/select>/mi]
        raise "no #{id} select on #{@page.uri}" unless select

        opts = []
        select.scan(/<option\b[^>]*>([^<]*)/i) do |(text)|
          value = html_attr(Regexp.last_match[0], "value") || text.strip
          next if value.empty?

          opts << [value, Relaton::Core::Escape.unescape_html(text).strip]
        end
        opts
      end

      def parse_result(page)
        body = page.body
        rows = []
        table = body[/<table\b[^>]*class="dashlist"[^>]*>.*?<\/table>/mi]
        if table
          tbody = table[/<tbody\b[^>]*>(.*?)<\/tbody>/mi, 1] || table
          tbody.scan(/<tr\b[^>]*>(.*?)<\/tr>/mi) do |(tr)|
            link = tr.match(
              %r{<strong\b[^>]*>.*?<a\b[^>]*\bhref="([^"]*)"[^>]*>(.*?)</a>}mi,
            )
            next unless link

            tds = tr.scan(/<td\b[^>]*>(.*?)<\/td>/mi).map(&:first)
            rows << Row.new(
              code: clean_html(link[2]),
              url: URI.join(page.uri.to_s, Relaton::Core::Escape.unescape_html(link[1])).to_s,
              committee: clean_html(tds[0]),
              status: clean_html(tds[2]),
            )
          end
        end
        Result.new(rows: rows, count: list_num(body),
                   truncated: body.include?(TRUNCATED_TEXT))
      end

      def list_num(body)
        tag = body[/<input\b[^>]*class="list-num"[^>]*>/i]
        tag ? html_attr(tag, "value").to_i : 0
      end

      def clean_html(html)
        Relaton::Core::Escape.unescape_html(html.to_s.gsub(/<[^>]+>/, " "))
           .gsub(/\s+/, " ").strip
      end

      def html_attr(token, name)
        m = token.match(/\b#{Regexp.escape(name)}\s*=\s*"([^"]*)"/i) ||
            token.match(/\b#{Regexp.escape(name)}\s*=\s*'([^']*)'/i)
        m && Relaton::Core::Escape.unescape_html(m[1])
      end
    end
  end
end
