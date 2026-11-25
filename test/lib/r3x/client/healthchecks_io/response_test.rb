# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class HealthchecksIOResponseTest < ActiveSupport::TestCase
      def run
        with_env("HEALTHCHECKS_IO_URL" => "https://hc-ping.com", "R3X_DRY_RUN" => "false", "R3X_HEALTHCHECKS_IO_DRY_RUN" => "false") { super }
      end

      setup do
        @ping_endpoint = "https://hc-ping.com"
        @check_uuid = "test-uuid-123"
        @ping_url = "#{@ping_endpoint}/#{@check_uuid}".freeze
        @client = HealthchecksIO.new(@check_uuid)
      end

      teardown do
        WebMock.reset!
      end

      test "success? returns true for successful response" do
        stub_request(:head, @ping_url).to_return(status: 200, body: "OK")

        response = @client.ping

        assert_predicate response, :success?
      end

      test "ping raises HTTPX::HTTPError on non-2xx response" do
        stub_request(:head, @ping_url).to_return(status: 500, body: "Error")

        assert_raises(HTTPX::HTTPError) do
          @client.ping
        end
      end

      test "status returns the HTTP status code" do
        stub_request(:head, @ping_url).to_return(status: 201, body: "Created")

        response = @client.ping

        assert_equal 201, response.status
      end

      test "body returns the response body" do
        stub_request(:head, @ping_url).to_return(status: 200, body: "Custom body")

        response = @client.ping

        assert_equal "Custom body", response.body
      end

      test "headers returns the response headers" do
        stub_request(:head, @ping_url)
          .to_return(status: 200, body: "OK", headers: { "Content-Type" => "text/plain" })

        response = @client.ping

        assert_equal "text/plain", response.headers["Content-Type"]
      end

      test "body_limit returns integer from Ping-Body-Limit header" do
        stub_request(:head, @ping_url)
          .to_return(status: 200, body: "OK", headers: { "Ping-Body-Limit" => "100000" })

        response = @client.ping

        assert_equal 100000, response.body_limit
      end

      test "body_limit returns nil when header not present" do
        stub_request(:head, @ping_url).to_return(status: 200, body: "OK")

        response = @client.ping

        assert_nil response.body_limit
      end

      test "to_s returns body as string" do
        stub_request(:head, @ping_url).to_return(status: 200, body: "Test body")

        response = @client.ping

        assert_equal "Test body", response.to_s
      end

      test "inspect shows status and success" do
        stub_request(:head, @ping_url).to_return(status: 200, body: "OK")

        response = @client.ping

        assert_equal "#<R3x::Client::HealthchecksIO::Response status=200 success=true>", response.inspect
      end
    end
  end
end
