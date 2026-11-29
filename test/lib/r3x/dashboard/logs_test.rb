# frozen_string_literal: true

require "test_helper"

module R3x
  module Dashboard
    class LogsTest < ActiveSupport::TestCase
      class FakeLogsClient
        attr_reader :calls

        def initialize(entries: [], error: nil)
          @entries = entries
          @error = error
          @calls = []
        end

        def query(**kwargs)
          calls << kwargs
          raise error if error

          entries
        end

        private

        attr_reader :entries, :error
      end

      setup do
        @original_url = ENV["R3X_VICTORIA_LOGS_URL"]
        ENV["R3X_VICTORIA_LOGS_URL"] = "http://victoria-logs.test:9428"
        Logs.stubs(provider_name: "victorialogs")
      end

      teardown do
        ENV["R3X_VICTORIA_LOGS_URL"] = @original_url
      end

      test "returns unavailable state when provider is missing" do
        Logs.stubs(provider_name: nil)
        logs = Logs

        result = logs.run_logs(active_job_id: "aj-123")

        assert_not result[:configured]
        assert_empty result[:entries]
        assert_not result.fetch(:truncated)
      end

      test "returns unavailable state when provider-specific config is missing" do
        ENV.delete("R3X_VICTORIA_LOGS_URL")

        result = Logs.run_logs(active_job_id: "aj-123")

        assert_not result[:configured]
        assert_empty result[:entries]
        assert_not result.fetch(:truncated)
      end

      test "unsupported provider is enabled but not configured" do
        Logs.stubs(provider_name: "unknown")

        assert_predicate Logs, :enabled?
        assert_not_predicate Logs, :configured?
      end

      test "queries run logs by run active job id" do
        client = FakeLogsClient.new(entries: [
          {
            "_time" => "2026-04-15T12:00:01Z",
            "_msg"  => MultiJSON.generate("level" => "info", "message" => "hello"),
          },
        ])

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)

        assert result[:configured]
        assert_nil result[:error]
        assert_equal 1, result[:entries].size
        assert_includes client.calls.first[:query], 'tags:"r3x.run_active_job_id=aj-123"'
        assert_not_includes client.calls.first[:query], '_msg:"r3x.run_active_job_id=aj-123"'
        assert_includes client.calls.first[:query], "exception_class"
        assert_includes client.calls.first[:query], "trace"
        assert_includes client.calls.first[:query], "| sort by (_time desc) limit 151"
        assert_equal 151, client.calls.first[:limit]
        assert_equal run[:enqueued_at], client.calls.first[:start_at]
        assert_equal run[:finished_at], client.calls.first[:end_at]
      end

      [150, 151, 200].each do |record_count|
        test "run logs show the latest 150 of #{record_count} records in chronological order" do
          started_at = Time.zone.parse("2026-04-15T12:00:00Z")
          entries = record_count.downto(1).map do |number|
            {
              "_time" => (started_at + number.seconds).iso8601,
              "_msg"  => "Entry #{number}",
              "level" => number == record_count ? "error" : "info",
            }
          end
          client = FakeLogsClient.new(entries: entries.first(151))
          Logs.stubs(logs_client: client)

          result = Logs.run_logs(active_job_id: "aj-123", enqueued_at: started_at)

          assert_nil result[:error]
          assert_equal ((record_count - 149)..record_count).map { |number| "Entry #{number}" }, result[:entries].map { |entry| entry[:message] }
          assert_equal "error", result[:entries].last[:level]
          assert_equal record_count > 150, result.fetch(:truncated)
          assert_includes client.calls.first[:query], "| sort by (_time desc) limit 151"
          assert_equal 151, client.calls.first[:limit]
        end
      end

      test "run logs detect truncation before discarding malformed entries" do
        entries = Array.new(151) { { "level" => "trace", "_msg" => "Malformed entry" } }
        client = FakeLogsClient.new(entries:)
        Logs.stubs(logs_client: client)

        result = Logs.run_logs(active_job_id: "aj-123")

        assert_nil result[:error]
        assert_empty result[:entries]
        assert result.fetch(:truncated)
      end

      test "run logs do not report truncation for an empty result" do
        client = FakeLogsClient.new
        Logs.stubs(logs_client: client)

        result = Logs.run_logs(active_job_id: "aj-123")

        assert_nil result[:error]
        assert_empty result[:entries]
        assert_not result.fetch(:truncated)
      end

      test "run logs read collector-extracted structured fields" do
        client = FakeLogsClient.new(entries: [
          {
            "_time"                     => "2026-04-15T12:00:01Z",
            "_msg"                      => "Workflow run completed",
            "level"                     => "info",
            "tags"                      => MultiJSON.generate(["ActiveJob", "r3x.run_active_job_id=aj-123", "r3x.trigger_key=schedule:123"]),
            "error_class"               => nil,
            "error_message"             => nil,
            "backtrace"                 => MultiJSON.generate([]),
            "kubernetes.container_name" => "app",
            "kubernetes.pod_name"       => "r3x-jobs-123",
          },
        ])

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)
        entry = result[:entries].first

        assert_equal "info", entry[:level]
        assert_equal "Workflow run completed", entry[:message]
        assert_equal ["ActiveJob"], entry[:tags]
        assert_nil entry[:backtrace]
      end

      test "run logs keep extracted error fields from collector" do
        client = FakeLogsClient.new(entries: [
          {
            "_time"                     => "2026-04-15T12:00:01Z",
            "_msg"                      => "Workflow run failed",
            "level"                     => "error",
            "tags"                      => ["ActiveJob", "r3x.run_active_job_id=aj-123"],
            "error_class"               => "NameError",
            "error_message"             => "uninitialized constant",
            "backtrace"                 => ["app/lib/a.rb:1", "app/lib/b.rb:2"],
            "kubernetes.container_name" => "app",
            "kubernetes.pod_name"       => "r3x-jobs-123",
          },
        ])

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)
        entry = result[:entries].first

        assert_equal "error", entry[:level]
        assert_equal "Workflow run failed", entry[:message]
        assert_equal "NameError", entry[:error_class]
        assert_equal "uninitialized constant", entry[:error_message]
        assert_equal ["app/lib/a.rb:1", "app/lib/b.rb:2"], entry[:backtrace]
      end

      test "run logs keep legacy extracted error fields from collector" do
        client = FakeLogsClient.new(entries: [
          {
            "_time"                     => "2026-04-15T12:00:01Z",
            "_msg"                      => "Workflow run failed",
            "level"                     => "error",
            "tags"                      => ["ActiveJob", "r3x.run_active_job_id=aj-123"],
            "exception_class"           => "NameError",
            "error"                     => "uninitialized constant",
            "trace"                     => ["app/lib/a.rb:1", "app/lib/b.rb:2"],
            "kubernetes.container_name" => "app",
            "kubernetes.pod_name"       => "r3x-jobs-123",
          },
        ])

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)
        entry = result[:entries].first

        assert_equal "error", entry[:level]
        assert_equal "Workflow run failed", entry[:message]
        assert_equal "NameError", entry[:error_class]
        assert_equal "uninitialized constant", entry[:error_message]
        assert_equal ["app/lib/a.rb:1", "app/lib/b.rb:2"], entry[:backtrace]
      end

      test "run logs strip repeated correlation tags from the message body" do
        client = FakeLogsClient.new(entries: [
          {
            "_time"                     => "2026-04-15T12:00:01Z",
            "_msg"                      => MultiJSON.generate(
              "level"   => "info",
              "message" => "[r3x.run_active_job_id=aj-123] [r3x.workflow_key=test_workflow] [r3x.trigger_key=schedule:123] [Workflows::TestWorkflow] Running workflow trigger_type=schedule",
            ),
            "kubernetes.container_name" => "app",
            "kubernetes.pod_name"       => "r3x-jobs-123",
          },
        ])

        run = {
          active_job_id: "aj-123",
          class_name: "Workflows::TestWorkflow",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
          trigger_key: "schedule:123",
          workflow_key: "test_workflow",
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)
        entry = result[:entries].first

        assert_equal "Running workflow trigger_type=schedule", entry[:message]
        assert_equal "info", entry[:level]
        assert_equal [], entry[:tags]
      end

      test "run logs preserve bracketed literal prefixes" do
        client = FakeLogsClient.new(entries: [
          {
            "_time" => "2026-04-15T12:00:01Z",
            "_msg"  => MultiJSON.generate(
              "level"   => "info",
              "message" => "[DRY-RUN]: Email send skipped",
            ),
          },
        ])

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)

        assert_equal "[DRY-RUN]: Email send skipped", result[:entries].first[:message]
        assert_equal [], result[:entries].first[:tags]
      end

      test "run logs read explicit level from structured payload" do
        client = FakeLogsClient.new(entries: [
          { "_time" => "2026-04-15T12:00:01Z", "_msg" => MultiJSON.generate("level" => "error", "message" => "Camera alert: driveway offline") },
          { "_time" => "2026-04-15T12:00:02Z", "_msg" => MultiJSON.generate("level" => "warn", "message" => "Retry scheduled after timeout") },
          { "_time" => "2026-04-15T12:00:03Z", "_msg" => MultiJSON.generate("level" => "info", "message" => "Workflow run completed") },
          { "_time" => "2026-04-15T12:00:04Z", "_msg" => MultiJSON.generate("level" => "debug", "message" => "Still working") },
        ].reverse)

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)

        assert_equal %w[error warn info debug], result[:entries].map { |entry| entry[:level] }
      end

      test "run logs preserve plaintext entries during json rollout" do
        client = FakeLogsClient.new(entries: [
          { "_time" => "2026-04-15T12:00:01Z", "_msg" => "not json at all" },
          { "_time" => "2026-04-15T12:00:02Z", "_msg" => MultiJSON.generate("level" => "info", "message" => "valid line") },
        ].reverse)

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)

        assert result[:configured]
        assert_nil result[:error]
        assert_equal 2, result[:entries].size
        assert_equal "unknown", result[:entries].first[:level]
        assert_equal "not json at all", result[:entries].first[:message]
        assert_equal "valid line", result[:entries].second[:message]
      end

      test "run logs preserve json messages that are not log envelopes" do
        raw_message = MultiJSON.generate("event" => "email_sent", "count" => 2)
        client = FakeLogsClient.new(entries: [
          { "_time" => "2026-04-15T12:00:01Z", "_msg" => raw_message },
          { "_time" => "2026-04-15T12:00:02Z", "_msg" => MultiJSON.generate("level" => "info", "message" => "valid line") },
        ].reverse)

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)

        assert result[:configured]
        assert_nil result[:error]
        assert_equal 2, result[:entries].size
        assert_equal "unknown", result[:entries].first[:level]
        assert_equal raw_message, result[:entries].first[:message]
        assert_equal "valid line", result[:entries].second[:message]
      end

      test "run logs skip entries with invalid level" do
        client = FakeLogsClient.new(entries: [
          { "_time" => "2026-04-15T12:00:01Z", "_msg" => MultiJSON.generate("level" => "trace", "message" => "bad level") },
          { "_time" => "2026-04-15T12:00:02Z", "_msg" => MultiJSON.generate("level" => "info", "message" => "valid line") },
        ].reverse)

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)

        assert result[:configured]
        assert_nil result[:error]
        assert_equal 1, result[:entries].size
        assert_equal "valid line", result[:entries].first[:message]
      end

      test "parses structured error fields from hash payload" do
        client = FakeLogsClient.new(entries: [
          {
            "_time"                     => "2026-04-15T12:00:01Z",
            "_msg"                      => MultiJSON.generate(
              "level"         => "error",
              "message"       => "Workflow run failed",
              "error_class"   => "NameError",
              "error_message" => "uninitialized constant",
              "backtrace"     => ["app/lib/a.rb:1", "app/lib/b.rb:2"],
            ),
            "kubernetes.container_name" => "app",
            "kubernetes.pod_name"       => "r3x-jobs-123",
          },
        ])

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)
        entry = result[:entries].first

        assert_equal "error", entry[:level]
        assert_equal "Workflow run failed", entry[:message]
        assert_equal "NameError", entry[:error_class]
        assert_equal "uninitialized constant", entry[:error_message]
        assert_equal ["app/lib/a.rb:1", "app/lib/b.rb:2"], entry[:backtrace]
      end

      test "does not treat ordinary log messages as error messages" do
        client = FakeLogsClient.new(entries: [
          {
            "_time" => "2026-04-15T12:00:01Z",
            "_msg"  => MultiJSON.generate(
              "level"   => "error",
              "message" => "Workflow run failed",
            ),
          },
        ])

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)
        entry = result[:entries].first

        assert_equal "Workflow run failed", entry[:message]
        assert_nil entry[:error_class]
        assert_nil entry[:error_message]
        assert_nil entry[:backtrace]
      end

      test "normalizes legacy structured error fields from hash payload" do
        client = FakeLogsClient.new(entries: [
          {
            "_time" => "2026-04-15T12:00:01Z",
            "_msg"  => MultiJSON.generate(
              "level"           => "error",
              "message"         => "Workflow run failed",
              "exception_class" => "NameError",
              "error"           => "uninitialized constant",
              "trace"           => ["app/lib/a.rb:1", "app/lib/b.rb:2"],
            ),
          },
        ])

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)
        entry = result[:entries].first

        assert_equal "Workflow run failed", entry[:message]
        assert_equal "NameError", entry[:error_class]
        assert_equal "uninitialized constant", entry[:error_message]
        assert_equal ["app/lib/a.rb:1", "app/lib/b.rb:2"], entry[:backtrace]
      end

      test "normalizes legacy exception_class when error_class is blank string" do
        client = FakeLogsClient.new(entries: [
          {
            "_time" => "2026-04-15T12:00:01Z",
            "_msg"  => MultiJSON.generate(
              "level"           => "error",
              "message"         => "Workflow run failed",
              "error_class"     => "",
              "exception_class" => "NameError",
              "error"           => "uninitialized constant",
            ),
          },
        ])

        run = {
          active_job_id: "aj-123",
          enqueued_at: Time.zone.parse("2026-04-15T12:00:00Z"),
          finished_at: Time.zone.parse("2026-04-15T12:00:30Z"),
        }

        Logs.stubs(logs_client: client)
        result = Logs.run_logs(run)
        entry = result[:entries].first

        assert_equal "Workflow run failed", entry[:message]
        assert_equal "NameError", entry[:error_class]
        assert_equal "uninitialized constant", entry[:error_message]
      end

      test "returns provider error when provider is unsupported" do
        Logs.stubs(provider_name: "unknown")
        result = Logs.run_logs(active_job_id: "aj-123")

        assert result[:configured]
        assert_equal "Unsupported logs provider: unknown", result[:error]
        assert_not result.fetch(:truncated)
      end

      test "returns provider error when query fails" do
        client = FakeLogsClient.new(error: HTTPX::ConnectionError.new("boom"))
        Logs.stubs(logs_client: client)

        result = Logs.run_logs(active_job_id: "aj-123")

        assert result[:configured]
        assert_equal "boom", result[:error]
        assert_not result.fetch(:truncated)
      end
    end
  end
end
