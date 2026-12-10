# frozen_string_literal: true

require "test_helper"

module R3x
  module Dashboard
    class WorkflowRunEnqueuerTest < ActiveSupport::TestCase
      WORKFLOW_JOB_CLASS_NAME = DashboardTestWorkflows.ensure_class("TestWorkflow").freeze

      include ActiveJob::TestHelper

      setup do
        TestDbCleanup.clear_runtime_tables!
        clear_enqueued_jobs
      end

      teardown do
        clear_enqueued_jobs
        TestDbCleanup.clear_runtime_tables!
      end

      test "enqueue without trigger key uses the persisted direct recurring target with manual arguments" do
        SolidQueue::RecurringTask.create!(
          key: "workflow:test_workflow:schedule:123",
          schedule: "0 * * * *",
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:123"],
          queue_name: "critical",
          priority: 7,
          static: false,
        )

        request_id = nil
        assert_difference -> { SolidQueue::Job.where(class_name: "R3x::Workflow::EnqueueJob").count }, 1 do
          request_id = Workflow::RunEnqueuer.new(workflow_key: "test_workflow", trigger_key: nil).enqueue!
        end

        request = ::Dashboard::EnqueueRequest.find(request_id)

        assert_equal "critical", request.queue_name
        assert_equal 7, request.priority
        assert_equal [], request.workflow_arguments.second
      end

      test "enqueue without trigger key prefers current recurring task metadata over the last run" do
        SolidQueue::RecurringTask.create!(
          key: "workflow:test_workflow:schedule:123",
          schedule: "0 * * * *",
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:123"],
          queue_name: "critical",
          priority: 7,
          static: false,
        )
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:123"],
          queue_name: "old_queue",
          priority: 2,
          finished_at: 30.seconds.ago,
          created_at: 2.minutes.ago,
          updated_at: 30.seconds.ago,
        )

        request_id = nil
        assert_difference -> { SolidQueue::Job.where(class_name: "R3x::Workflow::EnqueueJob").count }, 1 do
          request_id = Workflow::RunEnqueuer.new(workflow_key: "test_workflow", trigger_key: nil).enqueue!
        end

        request = ::Dashboard::EnqueueRequest.find(request_id)

        assert_equal "critical", request.queue_name
        assert_equal 7, request.priority
      end

      test "enqueue without trigger key falls back to the last visible direct workflow run metadata" do
        DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["feed:123", { trigger_payload: { "id" => "42" } }],
          queue_name: "feeds",
          priority: 3,
          finished_at: 30.seconds.ago,
          created_at: 2.minutes.ago,
          updated_at: 30.seconds.ago,
        )

        request_id = nil
        assert_difference -> { SolidQueue::Job.where(class_name: "R3x::Workflow::EnqueueJob").count }, 1 do
          request_id = Workflow::RunEnqueuer.new(workflow_key: "test_workflow", trigger_key: nil).enqueue!
        end

        request = ::Dashboard::EnqueueRequest.find(request_id)

        assert_equal "feeds", request.queue_name
        assert_equal 3, request.priority
        assert_equal [], request.workflow_arguments.second
      end

      test "enqueue without trigger key matches recurring tasks for workflow key literally" do
        ensure_workflow_job_class("FooBar")
        ensure_workflow_job_class("Foo1bar")

        SolidQueue::RecurringTask.create!(
          key: "workflow:foo_bar:schedule:1",
          schedule: "0 * * * *",
          class_name: "Workflows::FooBar",
          arguments: ["schedule:1"],
          queue_name: "expected",
          priority: 7,
          static: false,
        )
        SolidQueue::RecurringTask.create!(
          key: "workflow:foo1bar:schedule:1",
          schedule: "0 * * * *",
          class_name: "Workflows::Foo1bar",
          arguments: ["schedule:1"],
          queue_name: "wrong",
          priority: 1,
          static: false,
        )

        request_id = nil
        assert_difference -> { SolidQueue::Job.where(class_name: "R3x::Workflow::EnqueueJob").count }, 1 do
          request_id = Workflow::RunEnqueuer.new(workflow_key: "foo_bar", trigger_key: nil).enqueue!
        end

        request = ::Dashboard::EnqueueRequest.find(request_id)

        assert_equal "Workflows::FooBar", request.workflow_arguments.first
        assert_equal "expected", request.queue_name
        assert_equal 7, request.priority
      end

      test "enqueue with recurring workflow trigger uses direct workflow class and queue metadata" do
        SolidQueue::RecurringTask.create!(
          key: "workflow:test_workflow:schedule:123",
          schedule: "0 * * * *",
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:123"],
          queue_name: "critical",
          priority: 7,
          static: false,
        )

        request_id = nil
        assert_difference -> { SolidQueue::Job.where(class_name: "R3x::Workflow::EnqueueJob").count }, 1 do
          request_id = Workflow::RunEnqueuer.new(workflow_key: "test_workflow", trigger_key: "schedule:123").enqueue!
        end

        request = ::Dashboard::EnqueueRequest.find(request_id)

        assert_equal "critical", request.queue_name
        assert_equal 7, request.priority
        assert_equal ["schedule:123"], request.workflow_arguments.second
      end

      test "enqueue without direct target raises a key error" do
        assert_raises(KeyError) do
          Workflow::RunEnqueuer.new(workflow_key: "missing_workflow", trigger_key: nil).enqueue!
        end
      end

      test "enqueue with unknown trigger key raises from recurring task lookup" do
        assert_raises(ActiveRecord::RecordNotFound) do
          Workflow::RunEnqueuer.new(workflow_key: "test_workflow", trigger_key: "missing:123").enqueue!
        end
      end

      private

      def ensure_workflow_job_class(name)
        workflows = if Object.const_defined?(:Workflows, false)
          Object.const_get(:Workflows)
        else
          Object.const_set(:Workflows, Module.new)
        end

        return workflows.const_get(name, false) if workflows.const_defined?(name, false)

        workflows.const_set(name, Class.new(R3x::TestSupport::DashboardWorkflowJob))
      end
    end
  end
end
