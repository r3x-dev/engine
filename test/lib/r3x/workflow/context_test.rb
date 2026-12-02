# frozen_string_literal: true

require "test_helper"

module R3x
  module Workflow
    class ExecutionTest < ActiveSupport::TestCase
      CRON_KEY = "workflow:test_workflow:schedule:daily"

      test "previous_run_at returns nil without a retained occurrence" do
        execution = Execution.new(workflow_key: "test_workflow", trigger_key: "schedule:daily")

        assert_nil execution.previous_run_at
        assert_predicate execution, :first_run?
      end

      test "first recurring execution ignores current and later occurrences" do
        current_run_at = 1.hour.ago.change(usec: 0)
        current_job = enqueue_cron_job(current_run_at)
        enqueue_cron_job(current_run_at + 1.hour)
        execution = Execution.new(workflow_key: "test_workflow", trigger_key: "schedule:daily", active_job_id: current_job.active_job_id)

        assert_nil execution.previous_run_at
        assert_predicate execution, :first_run?
      end

      test "a rescheduled job still uses its original cron occurrence" do
        previous_run_at = 2.hours.ago.change(usec: 0)
        current_run_at = previous_run_at + 1.hour
        enqueue_cron_job(previous_run_at)
        current_job = enqueue_cron_job(current_run_at)
        enqueue_cron_job(current_run_at + 1.hour)
        execution = Execution.new(workflow_key: "test_workflow", trigger_key: "schedule:daily", active_job_id: current_job.active_job_id)

        current_job.update!(scheduled_at: Time.current + 1.hour)

        assert_equal previous_run_at, execution.previous_run_at
        assert_not_predicate execution, :first_run?
      end

      test "a manual execution uses the latest retained occurrence and memoizes it" do
        latest_run_at = 1.hour.ago.change(usec: 0)
        enqueue_cron_job(latest_run_at)
        enqueue_cron_job(latest_run_at - 1.hour)
        manual_job = GoodJob::Job.enqueue(R3x::TestSupport::DashboardWorkflowJob.new("schedule:daily"))
        execution = Execution.new(workflow_key: "test_workflow", trigger_key: "schedule:daily", active_job_id: manual_job.active_job_id)

        assert_equal latest_run_at, execution.previous_run_at
        assert_not_predicate execution, :first_run?

        enqueue_cron_job(latest_run_at + 1.hour)

        assert_equal latest_run_at, execution.previous_run_at
      end

      private

      def enqueue_cron_job(cron_at)
        GoodJob::CurrentThread.within do |current_thread|
          current_thread.cron_key = CRON_KEY
          current_thread.cron_at = cron_at
          GoodJob::Job.enqueue(R3x::TestSupport::DashboardWorkflowJob.new("schedule:daily"))
        end
      end
    end

    class ContextTest < ActiveSupport::TestCase
      test "has trigger and execution" do
        trigger = R3x::Triggers::Schedule.new(cron: "0 13 * * *")
        trigger_execution = R3x::TriggerManager::Execution.new(trigger:, workflow_key: "test")
        ctx = Context.new(trigger: trigger_execution, workflow_key: "test")

        assert_equal :schedule, ctx.trigger.type
        assert_predicate ctx.trigger, :schedule?
        assert_kind_of Execution, ctx.execution
      end

      test "client proxy builds gmail client from project" do
        trigger = R3x::Triggers::Schedule.new(cron: "0 13 * * *")
        trigger_execution = R3x::TriggerManager::Execution.new(trigger:, workflow_key: "test")
        ctx = Context.new(trigger: trigger_execution, workflow_key: "test")
        gmail = ctx.client.gmail(project: "MISSING")

        assert_instance_of R3x::Client::Google::Gmail, gmail
      end

      test "client proxy builds google translate client from project" do
        trigger = R3x::Triggers::Schedule.new(cron: "0 13 * * *")
        trigger_execution = R3x::TriggerManager::Execution.new(trigger:, workflow_key: "test")
        ctx = Context.new(trigger: trigger_execution, workflow_key: "test")
        translate = ctx.client.google_translate(project: "MISSING")

        assert_instance_of R3x::Client::Google::Translate, translate
      end

      test "client proxy builds discord webhook client" do
        with_env("DISCORD_WEBHOOK_URL_TEST" => "https://discord.test/webhook") do
          ctx = Context.new(
            trigger: R3x::TriggerManager::Execution.new(
              trigger: R3x::Triggers::Schedule.new(cron: "0 13 * * *"),
              workflow_key: "test",
            ),
            workflow_key: "test",
          )
          discord = ctx.client.discord(webhook_url_env: "DISCORD_WEBHOOK_URL_TEST")

          assert_instance_of R3x::Client::Discord, discord
        end
      end

      test "client proxy builds healthchecks client" do
        with_env("HEALTHCHECKS_IO_URL" => "https://hc-ping.test") do
          ctx = Context.new(
            trigger: R3x::TriggerManager::Execution.new(
              trigger: R3x::Triggers::Schedule.new(cron: "0 13 * * *"),
              workflow_key: "test",
            ),
            workflow_key: "test",
          )
          healthchecks = ctx.client.healthchecks_io("test-check")

          assert_instance_of R3x::Client::HealthchecksIO, healthchecks
        end
      end

      test "client proxy parses rss feed" do
        stub_request(:get, "https://news.test/feed.xml")
          .to_return(
            status: 200,
            body: <<~XML,
              <?xml version="1.0" encoding="UTF-8"?>
              <rss version="2.0">
                <channel>
                  <title>News</title>
                  <item>
                    <title>First item</title>
                    <link>https://news.test/first</link>
                  </item>
                </channel>
              </rss>
            XML
            headers: { "Content-Type" => "application/rss+xml" },
          )
        ctx = Context.new(
          trigger: R3x::TriggerManager::Execution.new(
            trigger: R3x::Triggers::Schedule.new(cron: "0 13 * * *"),
            workflow_key: "test",
          ),
          workflow_key: "test",
        )

        feed = ctx.client.rss("https://news.test/feed.xml")

        assert_equal "First item", feed.items.first.title
      end

      test "client proxy yields persistent http client" do
        stub_request(:get, "https://api.test/one")
          .to_return(status: 200, body: "first")
        stub_request(:get, "https://api.test/two")
          .to_return(status: 200, body: "second")
        ctx = Context.new(
          trigger: R3x::TriggerManager::Execution.new(
            trigger: R3x::Triggers::Schedule.new(cron: "0 13 * * *"),
            workflow_key: "test",
          ),
          workflow_key: "test",
        )

        bodies = ctx.client.persistent_http(timeout: 30) do |http|
          [
            http.get("https://api.test/one").body.to_s,
            http.get("https://api.test/two").body.to_s,
          ]
        end

        assert_equal %w[first second], bodies
        assert_requested :get, "https://api.test/one"
        assert_requested :get, "https://api.test/two"
      end

      test "client proxy markdownify returns markdown string" do
        with_env("R3X_MARKDOWNIFY_DRY_RUN" => "false") do
          stub_request(:post, "https://markdown.new/")
            .to_return(
              status: 200,
              body: MultiJSON.generate({ "content" => "# Hello from markdown.new" }),
              headers: { "Content-Type" => "application/json" },
            )

          ctx = Context.new(
            trigger: R3x::TriggerManager::Execution.new(
              trigger: R3x::Triggers::Schedule.new(cron: "0 13 * * *"),
              workflow_key: "test",
            ),
            workflow_key: "test",
          )
          result = ctx.client.markdownify(url: "https://example.com")

          assert_equal "# Hello from markdown.new", result
        end
      end

      test "client proxy builds llm client for opencode provider with base env" do
        with_env("OPENCODE_GO_API_KEY" => "go-base-key") do
          ctx = Context.new(
            trigger: R3x::TriggerManager::Execution.new(
              trigger: R3x::Triggers::Schedule.new(cron: "0 13 * * *"),
              workflow_key: "test",
            ),
            workflow_key: "test",
          )
          llm = ctx.client.llm(api_key_env: "OPENCODE_GO_API_KEY")

          assert_instance_of R3x::Client::Llm, llm
          assert_equal({ provider: :opencode_go, assume_model_exists: true }, llm.instance_variable_get(:@chat_options))
          context = llm.instance_variable_get(:@llm_context)

          assert_equal "go-base-key", context.config.opencode_go_api_key
        end
      end

      test "client proxy builds llm client for opencode provider with suffixed env" do
        with_env("OPENCODE_GO_API_KEY_PROJECTA" => "go-test-key") do
          ctx = Context.new(
            trigger: R3x::TriggerManager::Execution.new(
              trigger: R3x::Triggers::Schedule.new(cron: "0 13 * * *"),
              workflow_key: "test",
            ),
            workflow_key: "test",
          )
          llm = ctx.client.llm(api_key_env: "OPENCODE_GO_API_KEY_PROJECTA")

          assert_instance_of R3x::Client::Llm, llm
          assert_equal({ provider: :opencode_go, assume_model_exists: true }, llm.instance_variable_get(:@chat_options))
          context = llm.instance_variable_get(:@llm_context)

          assert_equal "go-test-key", context.config.opencode_go_api_key
        end
      end

      test "client proxy uses default retry settings when not overridden" do
        with_env("OPENCODE_GO_API_KEY" => "go-base-key") do
          ctx = Context.new(
            trigger: R3x::TriggerManager::Execution.new(
              trigger: R3x::Triggers::Schedule.new(cron: "0 13 * * *"),
              workflow_key: "test",
            ),
            workflow_key: "test",
          )
          llm = ctx.client.llm(api_key_env: "OPENCODE_GO_API_KEY")
          context = llm.instance_variable_get(:@llm_context)

          assert_equal RubyLLM.config.max_retries, context.config.max_retries
          assert_in_delta RubyLLM.config.retry_interval, context.config.retry_interval
          assert_equal RubyLLM.config.retry_backoff_factor, context.config.retry_backoff_factor
        end
      end
    end
  end
end
