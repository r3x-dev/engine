# frozen_string_literal: true

require "test_helper"

module R3x
  module Dashboard
    class WorkflowSummariesTest < ActiveSupport::TestCase
      WORKFLOW_JOB_CLASS_NAME = DashboardTestWorkflows.ensure_class("TestWorkflow").freeze

      setup do
        clear_tables
      end

      test "builds summary with recurring task and healthy status" do
        ::Dashboard::RecurringTask.create!(
          key: "workflow:test_workflow:schedule:abc123",
          schedule: "0 * * * *",
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          queue_name: "default",
        )
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          finished_at: 1.minute.ago,
          created_at: 10.minutes.ago,
          updated_at: 1.minute.ago,
        )

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_equal "finished", summary.dig(:outcome, :status)
        assert_predicate summary[:next_trigger_at], :present?
        assert summary[:run_now_available]
        assert_equal 1, summary[:trigger_entries].size
        assert_predicate summary[:trigger_entries].first[:recurring_task], :present?
        assert summary[:trigger_entries].first[:run_now_available]
      end

      test "manual-only direct workflow runs stay visible without trigger metadata" do
        DashboardJobRows.create_job!(
          job_class_name: "Workflows::ManualOnlyWorkflow",
          arguments: [],
          finished_at: 1.minute.ago,
          created_at: 2.minutes.ago,
          updated_at: 1.minute.ago,
        )

        summary = Workflow::Summaries.new.find!("manual_only_workflow")

        assert summary[:run_now_available]
        assert_empty summary[:trigger_entries]
        assert_equal "Workflows::ManualOnlyWorkflow", summary[:class_name]
      end

      test "orders the catalog by health severity by default" do
        create_dashboard_workflow(workflow_key: "idle_workflow", trigger_key: "schedule:idle")
        create_dashboard_workflow(
          workflow_key: "healthy_workflow",
          trigger_key: "schedule:healthy",
          run_status: "finished",
          recorded_at: 3.minutes.ago,
        )
        create_dashboard_workflow(
          workflow_key: "failed_workflow",
          trigger_key: "schedule:failed",
          run_status: "failed",
          recorded_at: 2.minutes.ago,
        )
        summaries = Workflow::Summaries.new.all

        assert_equal %w[failed_workflow healthy_workflow idle_workflow], summaries.map { |summary| summary[:workflow_key] }
      end

      test "reverses health severity order when sorted descending" do
        create_dashboard_workflow(workflow_key: "idle_workflow", trigger_key: "schedule:idle")
        create_dashboard_workflow(
          workflow_key: "healthy_workflow",
          trigger_key: "schedule:healthy",
          run_status: "finished",
          recorded_at: 3.minutes.ago,
        )
        create_dashboard_workflow(
          workflow_key: "failed_workflow",
          trigger_key: "schedule:failed",
          run_status: "failed",
          recorded_at: 2.minutes.ago,
        )
        summaries = Workflow::Summaries.new(sort: "health", direction: "desc").all

        assert_equal %w[idle_workflow healthy_workflow failed_workflow], summaries.map { |summary| summary[:workflow_key] }
      end

      test "supports workflow and current run sorting" do
        DashboardJobRows.create_job!(job_class_name: "Workflows::ZetaWorkflow", arguments: [], **DashboardJobRows.running_at(5.minutes.ago))
        DashboardJobRows.create_job!(job_class_name: "Workflows::AlphaWorkflow", arguments: [], **DashboardJobRows.running_at(1.minute.ago))

        workflow_asc = Workflow::Summaries.new(sort: "workflow", direction: "asc").all
        workflow_desc = Workflow::Summaries.new(sort: "workflow", direction: "desc").all
        last_run_desc = Workflow::Summaries.new(sort: "last_run", direction: "desc").all
        last_run_asc = Workflow::Summaries.new(sort: "last_run", direction: "asc").all

        assert_equal %w[alpha_workflow zeta_workflow], workflow_asc.map { |summary| summary[:workflow_key] }
        assert_equal %w[zeta_workflow alpha_workflow], workflow_desc.map { |summary| summary[:workflow_key] }
        assert_equal %w[alpha_workflow zeta_workflow], last_run_desc.map { |summary| summary[:workflow_key] }
        assert_equal %w[zeta_workflow alpha_workflow], last_run_asc.map { |summary| summary[:workflow_key] }
      end

      test "sorting by Now puts unfinished work first and breaks idle ties by workflow" do
        create_dashboard_workflow(workflow_key: "alpha", trigger_key: "schedule:alpha", run_status: "finished", recorded_at: 2.minutes.ago)
        create_dashboard_workflow(workflow_key: "beta", trigger_key: "schedule:beta", run_status: "finished", recorded_at: 1.minute.ago)
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: 1.hour.ago, **DashboardJobRows.running_at(5.minutes.ago),
        )

        assert_equal %w[test_workflow alpha beta], Workflow::Summaries.new(sort: "last_run").all.pluck(:workflow_key)
      end

      test "Now prefers work ready to run over a future schedule without changing latest activity" do
        freeze_time
        scheduled = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], scheduled_at: 1.day.from_now)
        queued = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: 2.minutes.ago)
        sleeping = DashboardJobRows.create_job!(job_class_name: "Workflows::TestWorkflow", arguments: [], scheduled_at: 1.hour.from_now)
        sleeping.update!(serialized_params: sleeping.serialized_params.merge("resumptions" => 1))

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_equal queued.id, summary.dig(:current, :job_id)
        assert_equal scheduled.id, summary.dig(:last_run, :job_id)
        assert_equal 3, summary[:unfinished_count]

        travel_to sleeping.scheduled_at

        assert_equal sleeping.id, Workflow::Summaries.new.find!("test_workflow").dig(:current, :job_id)
      end

      test "Now shows the next start or wake-up and falls back to blocked work" do
        blocked = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [])
        DashboardJobRows.block_job!(job_id: blocked.id)
        scheduled = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], scheduled_at: 1.day.from_now)
        sleeping = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], scheduled_at: 1.hour.from_now)
        sleeping.update!(serialized_params: sleeping.serialized_params.merge("resumptions" => 1))
        current = -> { Workflow::Summaries.new.find!("test_workflow").dig(:current, :job_id) }

        assert_equal sleeping.id, current.call

        travel_to sleeping.scheduled_at
        sleeping.update!(finished_at: Time.current)

        assert_equal scheduled.id, current.call

        travel_to scheduled.scheduled_at
        scheduled.update!(finished_at: Time.current)

        assert_equal blocked.id, current.call
      end

      test "last run summary follows recorded activity instead of newest enqueue time" do
        job_class_name = DashboardTestWorkflows.ensure_class("OverlapWorkflow")

        ::Dashboard::RecurringTask.create!(
          key: "workflow:overlap_workflow:schedule:abc123",
          schedule: "0 * * * *",
          class_name: job_class_name,
          arguments: ["schedule:abc123"],
          queue_name: "default",
        )

        long_running_job = DashboardJobRows.create_job!(
          job_class_name:,
          arguments: ["schedule:abc123"],
          created_at: 10.minutes.ago,
          updated_at: 30.seconds.ago,
        )
        DashboardJobRows.fail_job!(job_id: long_running_job.id, error: "boom", created_at: 30.seconds.ago)

        DashboardJobRows.create_job!(
          job_class_name:,
          arguments: ["schedule:abc123"],
          finished_at: 2.minutes.ago,
          created_at: 5.minutes.ago,
          updated_at: 2.minutes.ago,
        )

        summary = Workflow::Summaries.new.find!("overlap_workflow")

        assert_equal "failed", summary.dig(:last_run, :status)
        assert_equal long_running_job.id, summary.dig(:last_run, :job_id)
        assert_equal long_running_job.id, summary.dig(:outcome, :job_id)
      end

      test "a previous execution finishing after a newer failure does not hide that failure" do
        waiting = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: 10.minutes.ago, scheduled_at: 1.hour.from_now,
        )
        waiting.update!(
          serialized_params: waiting.serialized_params.merge("continuation" => { "completed" => ["read"] }),
          updated_at: 3.minutes.ago,
        )
        failed = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: 5.minutes.ago, finished_at: 2.minutes.ago, error: "broken",
        )
        waiting.executions.create!(created_at: 4.minutes.ago, finished_at: 1.minute.ago)

        overview = Overview.new

        assert_equal [failed.id, waiting.id], overview.recent_runs.map { |run| run.fetch(:job_id) }
        assert_equal failed.id, overview.needs_attention.sole.dig(:last_run, :job_id)
      end

      test "only a completed run changes the last outcome" do
        freeze_time
        current = -> { Workflow::Summaries.new.find!("test_workflow").fetch(:outcome) }
        first = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: 2.minutes.ago)

        assert_nil current.call

        first.update!(finished_at: 1.minute.ago, error: "broken")
        fresh = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], queue_name: "other")

        assert_equal first.id, current.call.fetch(:job_id)
        fresh.update!(DashboardJobRows.running_at(Time.current))

        assert_equal "failed", current.call.fetch(:status)

        # A worker clock can be slightly ahead of the dashboard clock.
        fresh.update!(finished_at: 2.seconds.from_now, locked_by_id: nil, locked_at: nil)

        assert_equal "finished", current.call.fetch(:status)
        assert_empty Overview.new.needs_attention
      end

      test "cleaning up a success never brings an expired failure back to the overview" do
        GoodJob.configuration.stubs(:cleanup_preserved_jobs_before_seconds_ago).returns(1.day.to_i)
        failure = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: 2.days.ago, finished_at: 25.hours.ago, error: "broken",
        )
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: 24.hours.ago, finished_at: 23.hours.ago,
        )

        assert_equal "finished", Workflow::Summaries.new.find!("test_workflow").dig(:outcome, :status)
        travel 2.hours
        GoodJob.cleanup_preserved_jobs

        assert_equal [failure.id], ::Dashboard::Run.pluck(:id)
        assert_nil Workflow::Summaries.new.find!("test_workflow").fetch(:outcome)
        assert_empty Overview.new.needs_attention
      end

      test "last run summary orders sleeping runs by their latest queue activity" do
        recently_ready_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: 10.minutes.ago,
        )
        later_enqueued_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: 5.minutes.ago,
        )
        [recently_ready_job, later_enqueued_job].each do |job|
          job.update!(serialized_params: job.serialized_params.merge("resumptions" => 1))
        end
        recently_ready_job.update!(updated_at: 1.minute.ago, scheduled_at: 1.hour.from_now)
        later_enqueued_job.update!(updated_at: 3.minutes.ago, scheduled_at: 30.minutes.from_now)

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_equal recently_ready_job.id, summary.dig(:last_run, :job_id)
        assert_equal later_enqueued_job.id, summary.dig(:current, :job_id)
      end

      test "last run summary counts the final resumed execution" do
        ::Dashboard::RecurringTask.create!(
          key: "workflow:test_workflow:schedule:abc123",
          schedule: "0 * * * *",
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          queue_name: "default",
        )

        final_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          finished_at: 1.minute.ago,
          created_at: 3.minutes.ago,
          updated_at: 1.minute.ago,
        )
        final_job.update!(
          serialized_params: final_job.serialized_params.merge(
            "continuation" => { "completed" => %w[check_camera_1 check_camera_2] },
            "resumptions"  => 1,
          ),
        )

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_equal final_job.id, summary.dig(:last_run, :job_id)
        assert_equal 2, summary.dig(:last_run, :resumptions)
      end

      test "builds all summaries without per-workflow run lookups" do
        create_dashboard_workflow(
          workflow_key: "first_workflow",
          trigger_key: "schedule:first",
          run_status: "finished",
          recorded_at: 3.minutes.ago,
        )
        create_dashboard_workflow(
          workflow_key: "second_workflow",
          trigger_key: "schedule:second",
          run_status: "failed",
          recorded_at: 1.minute.ago,
        )

        Workflow::Runs.stubs(:new).raises("per-workflow run lookup")

        summaries = ActiveRecord::Base.uncached do
          # One catalog lookup and one summary query, regardless of workflow count.
          assert_queries_match(/FROM "good_jobs"/, count: 2) do
            assert_queries_match(/FROM "r3x_recurring_tasks"/, count: 1) { Workflow::Summaries.new.all }
          end
        end

        assert_equal %w[second_workflow first_workflow], summaries.map { |summary| summary[:workflow_key] }
        assert_equal "failed", summaries.first.dig(:outcome, :status)
      end

      private

      def clear_tables
        TestDbCleanup.clear_runtime_tables!
      end

      def create_dashboard_workflow(workflow_key:, trigger_key:, run_status: nil, recorded_at: nil)
        job_class_name = DashboardTestWorkflows.ensure_class(workflow_key.camelize)

        ::Dashboard::RecurringTask.create!(
          key: "workflow:#{workflow_key}:#{trigger_key}",
          schedule: "0 * * * *",
          class_name: job_class_name,
          arguments: [trigger_key],
          queue_name: "default",
        )

        return if run_status.blank?

        job = DashboardJobRows.create_job!(
          job_class_name:,
          arguments: [trigger_key],
          finished_at: run_status == "finished" ? recorded_at : nil,
          created_at: recorded_at - 1.minute,
          updated_at: recorded_at,
        )

        return unless run_status == "failed"

        DashboardJobRows.fail_job!(job_id: job.id, error: "#{workflow_key} failed", created_at: recorded_at)
      end
    end
  end
end
