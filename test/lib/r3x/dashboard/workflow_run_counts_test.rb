# frozen_string_literal: true

require "test_helper"

module R3x
  module Dashboard
    class WorkflowRunCountsTest < ActiveSupport::TestCase
      WORKFLOW_JOB_CLASS_NAME = DashboardTestWorkflows.ensure_class("TestWorkflow").freeze

      setup do
        TestDbCleanup.clear_runtime_tables!
        seed_runtime_catalog
      end

      teardown do
        TestDbCleanup.clear_runtime_tables!
      end

      test "counts a job with multiple recent attempts once without loading job rows" do
        job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: 2.days.ago, scheduled_at: 1.hour.from_now,
        )
        3.times do
          job.executions.create!(created_at: 1.hour.ago, finished_at: 50.minutes.ago)
        end
        instantiated_rows = []
        subscriber = ->(event) do
          instantiated_rows << event.payload[:record_count] if event.payload[:class_name] == "Dashboard::Run"
        end

        ActiveSupport::Notifications.subscribed(subscriber, "instantiation.active_record") do
          assert_equal 1, Workflow::RunCounts.new.recent_activity_count(window: 24.hours)
        end

        assert_empty instantiated_rows
      end

      test "recent activity skips run queries when the catalog has no workflow classes" do
        counts = Workflow::RunCounts.new
        counts.stubs(:direct_class_names).returns([])
        ::Dashboard::Run.expects(:dashboard_visible).never

        assert_equal 0, counts.recent_activity_count(window: 24.hours)
      end

      test "activity window includes its boundaries and excludes older and future activity" do
        travel_to(Time.current.change(usec: 0)) do
          [24.hours.ago - 1.second, 24.hours.ago, Time.current, 1.second.from_now].each do |finished_at|
            DashboardJobRows.create_job!(
              job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: 3.days.ago, finished_at:,
            )
          end

          assert_equal 2, Workflow::RunCounts.new.recent_activity_count(window: 24.hours)
        end
      end

      test "counts running jobs and recent activity with dashboard visibility semantics" do
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          finished_at: 2.hours.ago,
          created_at: 3.hours.ago,
          updated_at: 2.hours.ago,
        )

        failed_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: 4.hours.ago,
          updated_at: 3.hours.ago,
        )
        DashboardJobRows.fail_job!(job_id: failed_job.id, error: "boom", created_at: 3.hours.ago)

        running_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: 6.hours.ago,
          updated_at: 5.hours.ago,
        )
        running_job.update!(DashboardJobRows.running_at(20.minutes.ago))

        queued_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: 12.hours.ago,
          updated_at: 12.hours.ago,
        )
        queued_job.update!(scheduled_at: 15.minutes.ago)

        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: 2.days.ago,
          updated_at: 2.days.ago,
          scheduled_at: 45.minutes.ago,
        )

        DashboardJobRows.create_job!(
          job_class_name: "CleanupJob",
          arguments: ["tmp/cache"],
          finished_at: 30.minutes.ago,
          created_at: 45.minutes.ago,
          updated_at: 30.minutes.ago,
        )

        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          finished_at: 2.days.ago,
          created_at: 2.days.ago - 5.minutes,
          updated_at: 2.days.ago,
        )

        counts = Workflow::RunCounts.new

        assert_equal 1, counts.running_count
        assert_equal 5, counts.recent_activity_count(window: 24.hours)
      end

      test "does not count future scheduled runs as recent activity" do
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: Time.current,
          updated_at: Time.current,
          scheduled_at: 2.hours.from_now,
        )

        counts = Workflow::RunCounts.new

        assert_equal 0, counts.recent_activity_count(window: 24.hours)
      end

      test "a sleeping continuation counts again when it becomes due" do
        job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], scheduled_at: 2.days.from_now,
        )
        job.update!(serialized_params: job.serialized_params.merge("continuation" => { "current" => ["read", 1] }))
        counts = Workflow::RunCounts.new

        assert_equal 1, counts.recent_activity_count(window: 24.hours)
        travel 36.hours

        assert_equal 0, counts.recent_activity_count(window: 24.hours)
        travel 13.hours

        assert_equal job.updated_at, Workflow::Runs.new.find!(job.id).fetch(:recorded_at)
        assert_equal [job.id], ::Dashboard::Run.active_during(job.updated_at..job.updated_at + 1.hour).ids
        assert_equal 1, counts.recent_activity_count(window: 24.hours)
        assert_equal 0, counts.recent_activity_count(window: 30.minutes)
      end

      test "does not count scheduled resumptions as running" do
        resumed_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: 3.minutes.ago,
          updated_at: 3.minutes.ago,
          scheduled_at: 2.minutes.from_now,
        )
        resumed_job.update!(serialized_params: resumed_job.serialized_params.merge("resumptions" => 1))

        assert_equal 0, Workflow::RunCounts.new.running_count
      end

      test "running count ignores queued backlog" do
        running_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: 2.hours.ago,
          updated_at: 2.hours.ago,
        )
        running_job.update!(DashboardJobRows.running_at(2.hours.ago))

        sleeping_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          created_at: 2.hours.ago,
          updated_at: 2.hours.ago,
          scheduled_at: 1.hour.from_now,
        )
        sleeping_job.update!(serialized_params: sleeping_job.serialized_params.merge("resumptions" => 1))

        75.times do |index|
          DashboardJobRows.create_job!(
            job_class_name: WORKFLOW_JOB_CLASS_NAME,
            arguments: ["schedule:abc123"],
            created_at: index.seconds.ago,
            updated_at: index.seconds.ago,
          )
        end

        assert_equal 1, Workflow::RunCounts.new.running_count
      end

      private

      def seed_runtime_catalog
        ::Dashboard::RecurringTask.create!(
          key: "workflow:test_workflow:schedule:abc123",
          schedule: "0 * * * *",
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          queue_name: "default",
        )
      end
    end
  end
end
