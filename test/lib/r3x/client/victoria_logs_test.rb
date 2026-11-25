# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class VictoriaLogsTest < ActiveSupport::TestCase
      teardown do
        WebMock.reset!
      end

      test "raises when R3X_VICTORIA_LOGS_URL is missing" do
        with_env("R3X_VICTORIA_LOGS_URL" => nil) do
          error = assert_raises(ArgumentError) do
            VictoriaLogs.new
          end

          assert_equal "Missing R3X_VICTORIA_LOGS_URL", error.message
        end
      end

      test "configured reflects default url env presence" do
        with_env("R3X_VICTORIA_LOGS_URL" => nil) do
          assert_not_predicate VictoriaLogs, :configured?
        end

        with_env("R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
          assert_predicate VictoriaLogs, :configured?
        end
      end

      test "supports custom url_env with matching prefix" do
        stub_request(:post, "http://custom-victoria-logs.test:9428/select/logsql/query")
          .with(body: hash_including("query" => "_msg:test | sort by (_time)"))
          .to_return(status: 200, body: "")

        client = with_env("R3X_VICTORIA_LOGS_URL_CUSTOM" => "http://custom-victoria-logs.test:9428") { VictoriaLogs.new(url_env: "R3X_VICTORIA_LOGS_URL_CUSTOM") }
        result = client.query(query: "_msg:test")

        assert_equal [], result
      end

      test "rejects url_env outside victoria logs prefix" do
        with_env("VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
          error = assert_raises(ArgumentError) do
            VictoriaLogs.new(url_env: "VICTORIA_LOGS_URL")
          end

          assert_equal "Env key must be 'R3X_VICTORIA_LOGS_URL' or start with 'R3X_VICTORIA_LOGS_URL_'", error.message
        end
      end

      test "queries and parses json lines" do
        stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
          .with(body: hash_including("query" => "_time:5m error | sort by (_time)", "limit" => "2"))
          .to_return(
            status: 200,
            body: [
              { "_time" => "2026-04-15T12:00:00Z", "_msg" => "first" }.to_json,
              { "_time" => "2026-04-15T12:00:01Z", "_msg" => "second" }.to_json,
            ].join("\n"),
          )

        client = with_env("R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") { VictoriaLogs.new }
        result = client.query(query: "_time:5m error", limit: 2)

        assert_equal 2, result.size
        assert_equal "first", result.first["_msg"]
        assert_equal "second", result.second["_msg"]
        assert_requested :post, "http://victoria-logs.test:9428/select/logsql/query",
          body: hash_including("query" => "_time:5m error | sort by (_time)")
      end

      test "keeps caller-provided sort pipe" do
        stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
          .with(body: hash_including("query" => "_time:5m error | sort by (_time desc)"))
          .to_return(status: 200, body: "")

        client = with_env("R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") { VictoriaLogs.new }
        client.query(query: "_time:5m error | sort by (_time desc)", limit: 2)

        assert_requested :post, "http://victoria-logs.test:9428/select/logsql/query"
      end

      test "preserves sub-second precision for start and end timestamps" do
        start_at = Time.zone.parse("2026-04-17T14:02:10.658368Z")
        end_at = Time.zone.parse("2026-04-17T14:09:42.734160Z")

        stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
          .with(body: hash_including(
            "start" => "2026-04-17T14:02:10.658368Z",
            "end"   => "2026-04-17T14:09:42.734160Z",
          ))
          .to_return(status: 200, body: "")

        client = with_env("R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") { VictoriaLogs.new }
        client.query(query: "_msg:test", start_at:, end_at:)

        assert_requested :post, "http://victoria-logs.test:9428/select/logsql/query"
      end
    end
  end
end
