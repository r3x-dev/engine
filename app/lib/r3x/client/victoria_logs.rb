# frozen_string_literal: true

module R3x
  module Client
    class VictoriaLogs
      DEFAULT_URL_ENV = "R3X_VICTORIA_LOGS_URL".freeze
      DEFAULT_TIMEOUT = "5s".freeze

      def self.configured?
        R3x::Env.fetch(DEFAULT_URL_ENV).present?
      end

      def initialize(url_env: DEFAULT_URL_ENV) # rubocop:disable R3x/NoSecureFetchInInitialize -- Queries require the logs endpoint.
        base_url = R3x::Env.secure_fetch(url_env, prefix: "#{DEFAULT_URL_ENV}_")
        @client = HTTPX.with(timeout: { connect_timeout: 5, operation_timeout: 10 })
        @base_url = base_url
      end

      def query(query:, start_at: nil, end_at: nil, limit: 100, timeout: DEFAULT_TIMEOUT)
        params = query_params(query:, start_at:, end_at:, limit:, timeout:)
        response = @client.post("#{@base_url}/select/logsql/query", form: params).raise_for_status

        parse_json_lines(response.body)
      end

      private

      attr_reader :client, :base_url

      def query_params(query:, start_at:, end_at:, limit:, timeout:)
        {
          "end"     => format_time(end_at),
          "limit"   => limit,
          "query"   => sort_query(query),
          "start"   => format_time(start_at),
          "timeout" => timeout,
        }.compact
      end

      def sort_query(query)
        query = query.to_s
        return query if query.match?(/\|\s*sort\b/)

        "#{query} | sort by (_time)"
      end

      def format_time(value)
        return if value.blank?

        value.respond_to?(:iso8601) ? value.iso8601(6) : value.to_s
      end

      def parse_json_lines(body)
        body.to_s.each_line.filter_map do |line|
          stripped = line.strip
          next if stripped.blank?

          MultiJSON.parse(stripped)
        end
      end
    end
  end
end
