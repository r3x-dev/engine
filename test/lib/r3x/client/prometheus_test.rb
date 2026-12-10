# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class PrometheusTest < ActiveSupport::TestCase
      teardown do
        WebMock.reset!
      end

      test "raises when PROMETHEUS_URL is missing" do
        with_env("PROMETHEUS_URL" => nil) do
          error = assert_raises(ArgumentError) do
            Prometheus.new
          end

          assert_equal "Missing PROMETHEUS_URL", error.message
        end
      end

      test "raises when PROMETHEUS_URL is blank" do
        with_env("PROMETHEUS_URL" => "") do
          error = assert_raises(ArgumentError) do
            Prometheus.new
          end

          assert_equal "Missing PROMETHEUS_URL", error.message
        end
      end

      test "supports custom url_env with matching prefix" do
        stub_request(:get, "http://custom-prom.test:9090/api/v1/query")
          .with(query: { "query" => "up" })
          .to_return(
            status: 200,
            body: {
              status: "success",
              data: { resultType: "vector", result: [] },
            }.to_json,
            headers: { "Content-Type" => "application/json" },
          )

        client = with_env("PROMETHEUS_URL_CUSTOM" => "http://custom-prom.test:9090") { Prometheus.new(url_env: "PROMETHEUS_URL_CUSTOM") }
        result = client.query("up")

        assert_equal "vector", result.result_type
      end

      test "rejects url_env that does not match prefix" do
        with_env("MY_PROM_URL" => "http://prom.test:9090") do
          error = assert_raises(ArgumentError) do
            Prometheus.new(url_env: "MY_PROM_URL")
          end

          assert_equal "Env key must be 'PROMETHEUS_URL' or start with 'PROMETHEUS_URL_'", error.message
        end
      end

      test "query returns result with series values" do
        stub_request(:get, "http://prometheus.test:9090/api/v1/query")
          .with(query: { "query" => 'up{job="test"}' })
          .to_return(
            status: 200,
            body: {
              status: "success",
              data: {
                resultType: "vector",
                result: [
                  { metric: { "__name__" => "up", "job" => "test" }, value: [1700000000, "1"] },
                ],
              },
            }.to_json,
            headers: { "Content-Type" => "application/json" },
          )

        client = with_env("PROMETHEUS_URL" => "http://prometheus.test:9090") { Prometheus.new }
        result = client.query('up{job="test"}')

        assert_equal "vector", result.result_type
        series = result.first

        assert_equal "1", series.value
        assert_equal 1700000000, series.timestamp
        assert_equal({ "__name__" => "up", "job" => "test" }, series.metric)
      end

      test "query raises on non-success status" do
        stub_request(:get, "http://prometheus.test:9090/api/v1/query")
          .with(query: { "query" => "up" })
          .to_return(status: 500, body: "internal error")

        client = with_env("PROMETHEUS_URL" => "http://prometheus.test:9090") { Prometheus.new }
        assert_raises(HTTPX::HTTPError) do
          client.query("up")
        end
      end
    end
  end
end
