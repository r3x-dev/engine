# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class HealthchecksIOTest < ActiveSupport::TestCase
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

      test "rejects a missing check UUID during dry-run construction" do
        with_env("R3X_DRY_RUN" => "true", "HEALTHCHECKS_IO_URL" => nil) do
          error = assert_raises(TypeError) { HealthchecksIO.new(nil) }

          assert_equal "check_uuid must be a String", error.message
        end
      end

      test "global dry run skips all pings and runs the lifecycle block without an endpoint" do
        with_env("R3X_DRY_RUN" => "true", "R3X_HEALTHCHECKS_IO_DRY_RUN" => "false", "HEALTHCHECKS_IO_URL" => nil) do
          client = R3x::Workflow::Context::Client.healthchecks_io(@check_uuid)
          executed = false

          assert_nil client.run { executed = true }
          assert executed
          assert_nil client.ping
          assert_nil client.fail(body: "failure")
          assert_nil client.log(lines: ["message"])
          assert_nil client.exit_status(code: 1)
          assert_not_requested :any, /.*/
        end
      end

      test "a real ping requires its endpoint at the time of use" do
        with_env("HEALTHCHECKS_IO_URL" => nil) do
          client = HealthchecksIO.new(@check_uuid)

          error = assert_raises(ArgumentError) { client.ping }

          assert_equal "Missing HEALTHCHECKS_IO_URL", error.message
          assert_not_requested :any, /.*/
        end
      end

      test "Healthchecks dry run preserves the original lifecycle error" do
        with_env("R3X_HEALTHCHECKS_IO_DRY_RUN" => "true", "HEALTHCHECKS_IO_URL" => nil) do
          client = HealthchecksIO.new(@check_uuid)

          error = assert_raises(RuntimeError) { client.run { raise "job failed" } }

          assert_equal "job failed", error.message
          assert_not_requested :any, /.*/
        end
      end

      test "run sends start ping, yields block, and sends success ping" do
        stub_request(:head, %r{#{@ping_url}/start\?.*}).to_return(status: 200, body: "OK")
        stub_request(:head, %r{#{@ping_url}\?.*}).to_return(status: 200, body: "OK")

        executed = false
        received_rid = nil

        @client.run do |client, rid|
          executed = true
          received_rid = rid

          assert_instance_of HealthchecksIO, client
          assert_match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/, rid)
        end

        assert executed
        assert_requested :head, "#{@ping_url}/start?rid=#{received_rid}", times: 1
        assert_requested :head, "#{@ping_url}?rid=#{received_rid}", times: 1
      end

      test "a failed start never executes the block or reports an outcome" do
        stub_request(:head, %r{#{@ping_url}/start\?.*}).to_return(status: 503)

        assert_raises(HTTPX::HTTPError) { @client.run { flunk "work started" } }
        assert_not_requested :head, %r{#{@ping_url}\?.*}
        assert_not_requested :post, %r{#{@ping_url}/fail\?.*}
      end

      test "run sends fail ping when block raises error" do
        stub_request(:head, %r{#{@ping_url}/start\?.*}).to_return(status: 200, body: "OK")
        stub_request(:post, %r{#{@ping_url}/fail\?.*}).to_return(status: 200, body: "OK")

        error = assert_raises(StandardError) do
          @client.run do |client, rid|
            raise StandardError, "Test error"
          end
        end

        assert_equal "Test error", error.message
        assert_requested :head, %r{#{@ping_url}/start\?.*}, times: 1
        assert_requested :post, %r{#{@ping_url}/fail\?.*}, times: 1
      end

      test "a rejected success ping propagates without reporting the completed work as failed" do
        stub_request(:head, %r{#{@ping_url}/start\?.*}).to_return(status: 200)
        stub_request(:head, %r{#{@ping_url}\?.*}).to_return(status: 503)
        failure = stub_request(:post, %r{#{@ping_url}/fail\?.*}).to_return(status: 200)

        assert_raises(HTTPX::HTTPError) { @client.run { :done } }
        assert_not_requested failure
      end

      test "a rejected failure ping logs the reporting error and preserves the work error" do
        stub_request(:head, %r{#{@ping_url}/start\?.*}).to_return(status: 200)
        failure = stub_request(:post, %r{#{@ping_url}/fail\?.*}).with(body: "work failed").to_return(status: 503)
        original = ArgumentError.new("work failed")

        output = capture_logged_output do
          raised = assert_raises(ArgumentError) { @client.run { raise original } }

          assert_same original, raised
        end

        assert_requested failure, times: 1
        assert_includes output, "Could not report job failure"
        assert_includes output, "HTTPX::HTTPError"
      end

      test "run raises ArgumentError when no block given" do
        error = assert_raises(ArgumentError) do
          @client.run
        end

        assert_equal "Block required", error.message
      end

      test "ping sends success signal" do
        request = stub_request(:head, @ping_url)
          .to_return(status: 200, body: "OK")

        response = @client.ping

        assert_predicate response, :success?
        assert_equal 200, response.status
        assert_equal "OK", response.body
        assert_requested request
      end

      test "ping sends success signal with body" do
        request = stub_request(:post, @ping_url)
          .with(body: "Custom data")
          .to_return(status: 200, body: "OK")

        response = @client.ping(body: "Custom data")

        assert_predicate response, :success?
        assert_requested request
      end

      test "ping sends rid parameter" do
        rid = "123e4567-e89b-12d3-a456-426614174000"
        stub_request(:head, "#{@ping_url}?rid=#{rid}").to_return(status: 200, body: "OK")

        response = @client.ping(rid:)

        assert_predicate response, :success?
        assert_requested :head, "#{@ping_url}?rid=#{rid}", times: 1
      end

      test "fail sends failure signal" do
        request = stub_request(:post, "#{@ping_url}/fail")
          .to_return(status: 200, body: "OK")

        response = @client.fail

        assert_predicate response, :success?
        assert_requested request
      end

      test "fail sends failure signal with body" do
        request = stub_request(:post, "#{@ping_url}/fail")
          .with(body: "Error details")
          .to_return(status: 200, body: "OK")

        response = @client.fail(body: "Error details")

        assert_predicate response, :success?
        assert_requested request
      end

      test "log sends log signal with array of lines" do
        request = stub_request(:post, "#{@ping_url}/log")
          .with(body: "Line 1\nLine 2\nLine 3")
          .to_return(status: 200, body: "OK")

        response = @client.log(lines: ["Line 1", "Line 2", "Line 3"])

        assert_predicate response, :success?
        assert_requested request
      end

      test "log sends log signal with string" do
        request = stub_request(:post, "#{@ping_url}/log")
          .with(body: "Single log line")
          .to_return(status: 200, body: "OK")

        response = @client.log(lines: "Single log line")

        assert_predicate response, :success?
        assert_requested request
      end

      test "exit_status sends exit code 0 as success" do
        request = stub_request(:head, "#{@ping_url}/0")
          .to_return(status: 200, body: "OK")

        response = @client.exit_status(code: 0)

        assert_predicate response, :success?
        assert_requested request
      end

      test "exit_status sends non-zero exit code as failure" do
        request = stub_request(:head, "#{@ping_url}/1")
          .to_return(status: 200, body: "OK")

        response = @client.exit_status(code: 1)

        assert_predicate response, :success?
        assert_requested request
      end

      test "uses a prefixed ping endpoint env with a trailing slash" do
        client = HealthchecksIO.new(@check_uuid, ping_endpoint_env: "HEALTHCHECKS_IO_URL_TEST")
        request = stub_request(:head, "#{@ping_endpoint}/ping/#{@check_uuid}").to_return(status: 200)

        with_env("HEALTHCHECKS_IO_URL_TEST" => "#{@ping_endpoint}/ping/") { client.ping }

        assert_requested request
      end

      test "rejects ping endpoint env outside healthchecks prefix" do
        with_env("OTHER_PING_URL" => @ping_endpoint) do
          assert_raises(ArgumentError) { HealthchecksIO.new(@check_uuid, ping_endpoint_env: "OTHER_PING_URL") }
        end
      end
    end
  end
end
