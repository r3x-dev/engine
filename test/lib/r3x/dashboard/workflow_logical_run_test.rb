# frozen_string_literal: true

require "test_helper"

module R3x
  module Dashboard
    class WorkflowLogicalRunTest < ActiveSupport::TestCase
      WORKFLOW_JOB_CLASS_NAME = DashboardTestWorkflows.ensure_class("TestWorkflow").freeze

      setup do
        TestDbCleanup.clear_runtime_tables!
      end

      teardown do
        TestDbCleanup.clear_runtime_tables!
      end

      test "builds the full logical run hash for a resumed workflow" do
        resumed_job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123", { trigger_payload: { "id" => "42" } }],
          created_at: 5.minutes.ago,
          updated_at: 3.minutes.ago,
          scheduled_at: 2.minutes.from_now,
        )
        resumed_job.update!(serialized_params: resumed_job.serialized_params.merge("resumptions" => 1))
        recurring_task = ::Dashboard::RecurringTask.create!(
          key: "workflow:test_workflow:schedule:abc123",
          schedule: "0 * * * *",
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          queue_name: "default",
        )

        logical_run = Workflow::LogicalRun.new(
          job: ::Dashboard::Run.find(resumed_job.id),
          workflow_key: "test_workflow",
          recurring_task:,
        ).to_h

        assert_equal resumed_job.active_job_id, logical_run[:active_job_id]
        assert_equal resumed_job.id, logical_run[:job_id]
        assert_equal "sleeping", logical_run[:status]
        assert_equal 1, logical_run[:resumptions]
        assert_nil logical_run[:finished_at]
        assert_equal "schedule:abc123", logical_run[:trigger_key]
        assert_equal({ "id" => "42" }, logical_run[:trigger_payload])
        assert_equal "0 * * * *", logical_run[:trigger_schedule]
        assert_equal resumed_job.created_at.to_i, logical_run[:enqueued_at].to_i
      end

      test "builds the summary hash for workflow summaries" do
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

        run = ::Dashboard::Run.find(final_job.id)
        summary = Workflow::LogicalRun.new(job: run, workflow_key: "test_workflow").summary

        assert_equal WORKFLOW_JOB_CLASS_NAME, summary[:class_name]
        assert_equal final_job.id, summary[:job_id]
        assert_equal "finished", summary[:status]
        assert_equal 2, summary[:resumptions]
        assert_equal "test_workflow", summary[:workflow_key]
      end
    end
  end
end
