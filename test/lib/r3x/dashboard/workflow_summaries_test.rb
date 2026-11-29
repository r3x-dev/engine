# frozen_string_literal: true

require "test_helper"

module R3x
  module Dashboard
    class WorkflowSummariesTest < ActiveSupport::TestCase
      WORKFLOW_JOB_CLASS_NAME = DashboardTestWorkflows.ensure_class("TestWorkflow").freeze

      setup do
        clear_tables
      end

      test "builds summary with recurring task and finished outcome" do
        SolidQueue::RecurringTask.create!(
          key: "workflow:test_workflow:schedule:abc123",
          schedule: "0 * * * *",
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          queue_name: "default",
          static: false,
        )
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          finished_at: 1.minute.ago,
          created_at: 10.minutes.ago,
          updated_at: 1.minute.ago,
        )

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_equal "Finished", summary[:health][:label]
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

      test "supports workflow and last run sorting" do
        create_dashboard_workflow(
          workflow_key: "zeta_workflow",
          trigger_key: "schedule:zeta",
          run_status: "finished",
          recorded_at: 5.minutes.ago,
        )
        create_dashboard_workflow(
          workflow_key: "alpha_workflow",
          trigger_key: "schedule:alpha",
          run_status: "finished",
          recorded_at: 1.minute.ago,
        )

        workflow_asc = Workflow::Summaries.new(sort: "workflow", direction: "asc").all
        workflow_desc = Workflow::Summaries.new(sort: "workflow", direction: "desc").all
        last_run_desc = Workflow::Summaries.new(sort: "last_run", direction: "desc").all
        last_run_asc = Workflow::Summaries.new(sort: "last_run", direction: "asc").all

        assert_equal %w[alpha_workflow zeta_workflow], workflow_asc.map { |summary| summary[:workflow_key] }
        assert_equal %w[zeta_workflow alpha_workflow], workflow_desc.map { |summary| summary[:workflow_key] }
        assert_equal %w[alpha_workflow zeta_workflow], last_run_desc.map { |summary| summary[:workflow_key] }
        assert_equal %w[zeta_workflow alpha_workflow], last_run_asc.map { |summary| summary[:workflow_key] }
      end

      test "last run summary follows recorded activity instead of newest enqueue time" do
        job_class_name = DashboardTestWorkflows.ensure_class("OverlapWorkflow")

        SolidQueue::RecurringTask.create!(
          key: "workflow:overlap_workflow:schedule:abc123",
          schedule: "0 * * * *",
          class_name: job_class_name,
          arguments: ["schedule:abc123"],
          queue_name: "default",
          static: false,
        )

        long_running_job = DashboardJobRows.create_job!(
          job_class_name:,
          arguments: ["schedule:abc123"],
          created_at: 10.minutes.ago,
          updated_at: 30.seconds.ago,
        )
        SolidQueue::FailedExecution.create!(job_id: long_running_job.id, error: "boom", created_at: 30.seconds.ago)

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
        assert_equal "Failed", summary.dig(:health, :label)
      end

      test "last run summary orders sleeping runs by their latest queue activity" do
        recently_ready_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          active_job_id: "older-continuation",
          created_at: 10.minutes.ago,
        )
        later_enqueued_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          active_job_id: "newer-continuation",
          created_at: 5.minutes.ago,
        )
        [recently_ready_job, later_enqueued_job].each do |job|
          job.update!(arguments: job.arguments.merge("resumptions" => 1))
        end
        SolidQueue::ReadyExecution.find_by!(job_id: recently_ready_job.id).update!(created_at: 1.minute.ago)
        SolidQueue::ReadyExecution.find_by!(job_id: later_enqueued_job.id).update!(created_at: 3.minutes.ago)

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_equal recently_ready_job.id, summary.dig(:last_run, :job_id)
      end

      test "last run summary counts the final resumed execution" do
        SolidQueue::RecurringTask.create!(
          key: "workflow:test_workflow:schedule:abc123",
          schedule: "0 * * * *",
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          queue_name: "default",
          static: false,
        )

        active_job_id = "aj-summary-finished-after-two-resumes"
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          active_job_id:,
          finished_at: 5.minutes.ago,
          created_at: 7.minutes.ago,
          updated_at: 5.minutes.ago,
        )
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          active_job_id:,
          finished_at: 3.minutes.ago,
          created_at: 5.minutes.ago,
          updated_at: 3.minutes.ago,
        )
        final_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          active_job_id:,
          finished_at: 1.minute.ago,
          created_at: 3.minutes.ago,
          updated_at: 1.minute.ago,
        )
        final_job.update!(
          arguments: final_job.arguments.merge(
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

        summaries = Workflow::Summaries.new.all

        assert_equal %w[second_workflow first_workflow], summaries.map { |summary| summary[:workflow_key] }
        assert_equal "Failed", summaries.first.dig(:health, :label)
      end

      %w[queued running blocked sleeping scheduled].each do |status|
        test "#{status} activity does not hide the last recorded failure" do
          failure = create_outcome_job(status: "failed", recorded_at: 5.minutes.ago)
          activity = create_active_job(status:)

          summary = Workflow::Summaries.new.find!("test_workflow")

          assert_equal status, summary.dig(:last_run, :status)
          assert_equal activity.id, summary.dig(:last_run, :job_id)
          assert_equal "failed", summary.dig(:health, :status)
          assert_equal failure.id, summary.dig(:last_outcome, :job_id)
          assert_equal "failure", summary.dig(:last_outcome, :error)
        end
      end

      test "completed continuation fragments do not replace an older outcome" do
        failure = create_outcome_job(status: "failed", recorded_at: 10.minutes.ago)
        create_outcome_job(status: "finished", recorded_at: 3.minutes.ago, active_job_id: "pending-continuation")
        continuation = create_active_job(status: "sleeping", active_job_id: "pending-continuation")

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_equal "sleeping", summary.dig(:last_run, :status)
        assert_equal continuation.id, summary.dig(:last_run, :job_id)
        assert_equal failure.id, summary.dig(:last_outcome, :job_id)
        assert_equal "failed", summary.dig(:health, :status)
      end

      test "a finished recovery replaces the failure while newer activity remains separate" do
        create_outcome_job(status: "failed", recorded_at: 10.minutes.ago)
        recovery = create_outcome_job(status: "finished", recorded_at: 3.minutes.ago)
        activity = create_active_job(status: "queued")

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_equal recovery.id, summary.dig(:last_outcome, :job_id)
        assert_equal "finished", summary.dig(:last_outcome, :status)
        assert_equal "healthy", summary.dig(:health, :status)
        assert_equal activity.id, summary.dig(:last_run, :job_id)
      end

      test "active runs without retained terminal evidence have no recorded outcome" do
        create_active_job(status: "running")

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_nil summary[:last_outcome]
        assert_equal "idle", summary.dig(:health, :status)
        assert_equal "No recorded outcome", summary.dig(:health, :label)
      end

      test "outcome keeps the failure owning the logical state instead of a newer finished fragment" do
        failure = create_outcome_job(status: "failed", recorded_at: 5.minutes.ago, active_job_id: "mixed-outcome")
        create_outcome_job(status: "finished", recorded_at: 2.minutes.ago, active_job_id: "mixed-outcome")

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_equal failure.id, summary.dig(:last_outcome, :job_id)
        assert_equal "failure", summary.dig(:last_outcome, :error)
        assert_equal failure.failed_execution.created_at.to_i, summary.dig(:last_outcome, :recorded_at).to_i
      end

      test "retry removing failure evidence during hydration does not produce a successful outcome" do
        failure = create_outcome_job(status: "failed", recorded_at: 5.minutes.ago)
        candidates = ::Dashboard::Run.latest_outcome_candidates(class_names: [WORKFLOW_JOB_CLASS_NAME])
        failure.failed_execution.destroy!
        ::Dashboard::Run.stubs(:latest_outcome_candidates).returns(candidates)

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_nil summary[:last_outcome]
        assert_equal "idle", summary.dig(:health, :status)
      end

      test "a continuation added during hydration invalidates the finished outcome candidate" do
        create_outcome_job(status: "finished", recorded_at: 5.minutes.ago, active_job_id: "racing-continuation")
        candidates = ::Dashboard::Run.latest_outcome_candidates(class_names: [WORKFLOW_JOB_CLASS_NAME])
        create_active_job(status: "sleeping", active_job_id: "racing-continuation")
        ::Dashboard::Run.stubs(:latest_outcome_candidates).returns(candidates)

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_nil summary[:last_outcome]
        assert_equal "sleeping", summary.dig(:last_run, :status)
      end

      test "failed fragments inside an active logical run are not terminal outcomes" do
        create_outcome_job(status: "failed", recorded_at: 5.minutes.ago, active_job_id: "running-recovery")
        create_active_job(status: "running", active_job_id: "running-recovery")

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_nil summary[:last_outcome]
        assert_equal "running", summary.dig(:last_run, :status)
        assert_equal "idle", summary.dig(:health, :status)
      end

      test "deleted outcome candidates are not reconstructed from stale objects" do
        failure = create_outcome_job(status: "failed", recorded_at: 5.minutes.ago, active_job_id: nil)
        candidates = ::Dashboard::Run.latest_outcome_candidates(class_names: [WORKFLOW_JOB_CLASS_NAME])
        failure.destroy!
        create_active_job(status: "queued")
        ::Dashboard::Run.stubs(:latest_outcome_candidates).returns(candidates)

        summary = Workflow::Summaries.new.find!("test_workflow")

        assert_nil summary[:last_outcome]
        assert_equal "No recorded outcome", summary.dig(:health, :label)
      end

      test "summary query count stays constant as workflows with outcomes are added" do
        create_dashboard_workflow(
          workflow_key: "first_workflow", trigger_key: "schedule:first", run_status: "failed", recorded_at: 3.minutes.ago,
        )
        initial_queries = summary_query_count
        5.times do |index|
          create_dashboard_workflow(
            workflow_key: "additional_#{index}", trigger_key: "schedule:#{index}", run_status: "failed", recorded_at: 1.minute.ago,
          )
        end

        assert_equal initial_queries, summary_query_count
      end

      private

      def summary_query_count
        queries = []
        subscriber = ->(event) { queries << event.payload[:sql] unless event.payload[:name] == "SCHEMA" }
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { Workflow::Summaries.new.all }
        queries.count { |sql| sql.match?(/\A\s*(SELECT|WITH)\b/i) }
      end

      def create_outcome_job(status:, recorded_at:, active_job_id: SecureRandom.uuid)
        job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id:,
          created_at: recorded_at - 1.minute, finished_at: status == "finished" ? recorded_at : nil,
        )
        SolidQueue::FailedExecution.create!(job_id: job.id, error: "failure", created_at: recorded_at) if status == "failed"
        job
      end

      def create_active_job(status:, active_job_id: SecureRandom.uuid)
        job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id:, created_at: 1.minute.ago,
        )
        case status
        when "running"
          process = SolidQueue::Process.create!(
            kind: "Worker", last_heartbeat_at: Time.current, pid: Process.pid, hostname: "test",
            metadata: "{}", name: "outcome-worker-#{job.id}",
          )
          SolidQueue::ClaimedExecution.create!(job_id: job.id, process_id: process.id)
        when "blocked"
          SolidQueue::ReadyExecution.where(job_id: job.id).delete_all
          SolidQueue::BlockedExecution.create!(
            job_id: job.id, queue_name: "default", priority: 0, concurrency_key: "outcome-#{job.id}", expires_at: 1.hour.from_now,
          )
        when "sleeping"
          job.update!(arguments: job.arguments.merge("resumptions" => 1))
        when "scheduled"
          SolidQueue::ReadyExecution.where(job_id: job.id).delete_all
          SolidQueue::ScheduledExecution.create!(job_id: job.id, queue_name: "default", priority: 0, scheduled_at: 1.hour.from_now)
        end
        job
      end

      def clear_tables
        TestDbCleanup.clear_runtime_tables!
      end

      def create_dashboard_workflow(workflow_key:, trigger_key:, run_status: nil, recorded_at: nil)
        job_class_name = DashboardTestWorkflows.ensure_class(workflow_key.camelize)

        SolidQueue::RecurringTask.create!(
          key: "workflow:#{workflow_key}:#{trigger_key}",
          schedule: "0 * * * *",
          class_name: job_class_name,
          arguments: [trigger_key],
          queue_name: "default",
          static: false,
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

        SolidQueue::FailedExecution.create!(job_id: job.id, error: "#{workflow_key} failed", created_at: recorded_at)
      end
    end
  end
end
