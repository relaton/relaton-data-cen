# frozen_string_literal: true

require "uri"
require "relaton/core"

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
  # `HEAD_LIST`, the ICS `ICS_LIST`) and, where a facet alone still
  # truncates, on the printed reference prefix (`ref` is a SQL LIKE pattern:
  # `%` matches any part of the designation).
  module Search
    DOMAIN = "https://standards.cencenelec.eu".freeze
    PAGE_LIMIT = 1000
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
        rescue Relaton::Core::HttpError, StandardError => e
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
        form = page.at_xpath("//form[@id='wwvFlowForm']")
        raise "no wwvFlowForm on #{page.uri}" unless form

        URI.join(page.uri.to_s, form[:action]).to_s
      end

      # The form controls in document order, as [name, value] pairs.
      #
      # `ref` fills the control whose id is STAND_REF; `facets` overrides the
      # named controls (selects come back with their first option selected —
      # the "- Committee -" placeholder — so an un-overridden select submits
      # the placeholder, exactly what the portal's own form posts).
      #
      # Every status checkbox is sent: the initial search page checks S1..S6
      # (leaving S7 Withdrawn unchecked) and the result page renders them all
      # unchecked, so the S1..S7 values are added after the hidden f20
      # STATUS_CHOICE key when any is missing. The portal lists all statuses
      # either way, but sending the full set keeps the two page states
      # equivalent.
      def form_fields(page, ref, facets)
        form = page.at_xpath("//form[@id='wwvFlowForm']")
        raise "no wwvFlowForm on #{page.uri}" unless form

        fields = form.xpath(".//input|.//select|.//textarea").filter_map do |el|
          name = el[:name]
          next if name.nil? || name.empty?

          value = field_value el
          value = facets[el[:id]] if el[:id] && facets.key?(el[:id])
          value = ref if el[:id] == "STAND_REF"
          next if value.nil?

          [name, value]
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

      # Mirrors Relaton::Cen::HitCollection#field_value.
      def field_value(el)
        case el.name
        when "select"
          opts = el.xpath("./option")
          sel = opts.find { |o| o[:"selected"] } || opts.first
          sel && (sel[:value] || sel.text)
        when "textarea"
          el.text
        else
          case el[:type].to_s.downcase
          when "checkbox", "radio" then el[:"checked"] ? (el[:value] || "on") : nil
          when "submit", "button", "image", "reset", "file" then nil
          else el[:value].to_s
          end
        end
      end

      def select_options(id)
        select = @page.at_xpath("//select[@id='#{id}']")
        raise "no #{id} select on #{@page.uri}" unless select

        select.xpath("./option").filter_map do |o|
          value = (o[:value] || o.text).to_s
          next if value.empty?

          [value, o.text.to_s.strip]
        end
      end

      def parse_result(page)
        rows = page.xpath("//table[@class='dashlist']/tbody/tr").filter_map do |tr|
          link = tr.at_xpath("td[2]/strong/a")
          next unless link

          Row.new(
            code: link.text.strip,
            url: URI.join(page.uri.to_s, link[:href]).to_s,
            committee: clean_text(tr.at_xpath("td[1]")),
            status: clean_text(tr.at_xpath("td[3]")),
          )
        end
        count = page.at_xpath("//input[@class='list-num']")&.[](:value).to_i
        Result.new(rows: rows, count: count,
                   truncated: page.body.include?(TRUNCATED_TEXT))
      end

      def clean_text(node)
        return "" unless node

        node.text.to_s.gsub(/\s+/, " ").strip
      end
    end
  end
end
