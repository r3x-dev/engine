# frozen_string_literal: true

require "test_helper"
require_relative "../../../fixtures/workflows/admission_workflow/workflow"

class R3x::Workflow::EnqueueJobTest < ActiveSupport::TestCase
  # Exercise the actual commit boundary, including before_commit rollbacks.
  self.use_transactional_tests = false

  setup do
    TestDbCleanup.clear_runtime_tables!
    @original_adapter = Workflows::AdmissionWorkflow.queue_adapter
    Workflows::AdmissionWorkflow.queue_adapter = :good_job
    @original_workflows = R3x::Workflow::Registry.all
    R3x::Workflow::Registry.register(Workflows::AdmissionWorkflow)
  end

  teardown do
    Workflows::AdmissionWorkflow.queue_adapter = @original_adapter
    R3x::Workflow::Registry.reset!
    @original_workflows.each { |workflow| R3x::Workflow::Registry.register(workflow) }
    TestDbCleanup.clear_runtime_tables!
  end

  test "admission resolves the real workflow and tracks its first continuation under one id" do
    arguments = ["manual:manual", { trigger_payload: { "partition" => "same" } }]
    request = enqueue_request(arguments)
    second_request = enqueue_request(arguments)

    assert_not_equal request.workflow_job_id, second_request.workflow_job_id
    assert_not_equal request.id, request.workflow_job_id
    assert_nil request.workflow_run

    perform(request)
    perform(second_request)

    run = request.workflow_run
    enqueued_at = run.created_at

    assert_equal request.workflow_job_id, run.id
    assert_equal request.workflow_job_id, run.active_job_id
    assert_equal arguments, ActiveJob::Arguments.deserialize(run.serialized_params.fetch("arguments"))
    assert_equal "finished", request.reload.status
    assert_equal ["admission/Workflows::AdmissionWorkflow/same"], GoodJob::Job.find(run.id).labels
    assert_equal "queued", run.status

    perform(run)

    assert_equal "sleeping", run.reload.status
    assert_equal 2, workflow_jobs.count
    assert_equal run.id, request.reload.workflow_run.id

    travel 2.minutes do
      perform(run)

      assert_equal "finished", run.reload.status
      assert_equal 1, run.observed_resumptions
      assert_equal 2, GoodJob::Job.find(run.id).executions.count
      detail = R3x::Dashboard::Workflow::Runs.new.find!(run.id)

      assert_equal enqueued_at, detail[:enqueued_at]
      assert_equal GoodJob::Job.find(run.id).executions.minimum(:created_at), detail[:started_at]
    end
  end

  test "failed class resolution remains a failed admission request without a workflow run" do
    request = enqueue_request([], class_name: "Workflows::NotMounted")

    result = perform(request)

    assert_instance_of NameError, result.unhandled_error
    assert_equal "failed", request.reload.status
    assert_empty workflow_jobs
  end

  test "a removed trigger fails admission before the worker enqueues the workflow" do
    request = enqueue_request(["schedule:removed"])

    result = perform(request)

    assert_instance_of ArgumentError, result.unhandled_error
    assert_includes result.unhandled_error.message, "schedule:removed"
    assert_equal "failed", request.reload.status
    assert_empty workflow_jobs
  end

  test "recovery completes an interrupted request whose workflow was already enqueued" do
    arguments = ["manual:manual"]
    request = enqueue_request(arguments)
    request.update!(performed_at: 1.minute.ago)
    workflow = Workflows::AdmissionWorkflow.new(*arguments)
    workflow.job_id = request.workflow_job_id
    original_run = GoodJob::Job.enqueue(workflow)

    perform(request)

    assert_equal "finished", request.reload.status
    assert_equal original_run.id, workflow_jobs.sole.id
  end

  test "a real enqueue callback abort is visible as an admission failure" do
    request = enqueue_request(["manual:manual", { trigger_payload: { "callback" => "abort" } }])

    result = perform(request)

    assert_instance_of RuntimeError, result.unhandled_error
    assert_includes result.unhandled_error.message, "aborted or discarded"
    assert_equal "failed", request.reload.status
    assert_empty workflow_jobs
  end

  test "a callback that rolls back the insert cannot acknowledge a missing workflow" do
    request = enqueue_request(["manual:manual", { trigger_payload: { "callback" => "rollback_enqueued_child" } }])

    result = perform(request)

    assert_instance_of RuntimeError, result.unhandled_error
    assert_includes result.unhandled_error.message, "aborted or discarded"
    assert_equal "failed", request.reload.status
    assert_empty workflow_jobs
  end

  test "a failing after_enqueue callback leaves no executable workflow" do
    request = enqueue_request(["manual:manual", { trigger_payload: { "callback" => "raise_after_enqueue" } }])

    result = perform(request)

    assert_equal "Admission callback failed", result.unhandled_error.message
    assert_equal "failed", request.reload.status
    assert_empty workflow_jobs
  end

  test "a rollback at commit fails admission without leaving a workflow" do
    request = enqueue_request(["manual:manual", { trigger_payload: { "callback" => "rollback_before_commit" } }])

    result = perform(request)

    assert_instance_of RuntimeError, result.unhandled_error
    assert_includes result.unhandled_error.message, "admission was rolled back"
    assert_equal "failed", request.reload.status
    assert_empty workflow_jobs
  end

  test "admission preserves the resolved queue from a prefixed workflow" do
    workflow = Workflows::AdmissionWorkflow
    workflow.stubs(:queue_name_prefix).returns("prod")
    queue_name = workflow.new.set(queue: :critical).queue_name
    id = Dashboard::DirectWorkflowEnqueuer.enqueue!(class_name: workflow.name, arguments: [], queue_name:, priority: 2)
    request = Dashboard::EnqueueRequest.find(id)

    perform(request)

    assert_equal "prod_critical", request.queue_name
    assert_equal request.queue_name, request.workflow_run.queue_name
  end

  test "an inline adapter cannot execute a workflow during admission" do
    Workflows::AdmissionWorkflow.queue_adapter = GoodJob::Adapter.new(execution_mode: :inline)
    request = enqueue_request(["manual:manual"])

    result = perform(request)

    assert_instance_of ArgumentError, result.unhandled_error
    assert_includes result.unhandled_error.message, "immediate GoodJob enqueue"
    assert_equal "failed", request.reload.status
    assert_empty workflow_jobs
    assert_empty GoodJob::Execution.where(active_job_id: request.workflow_job_id)
  end

  test "admission rejects deferred enqueue before it can escape the transaction" do
    original_setting = Workflows::AdmissionWorkflow.enqueue_after_transaction_commit
    Workflows::AdmissionWorkflow.enqueue_after_transaction_commit = true
    request = enqueue_request(["manual:manual"])

    result = perform(request)

    assert_instance_of ArgumentError, result.unhandled_error
    assert_includes result.unhandled_error.message, "immediate GoodJob enqueue"
    assert_equal "failed", request.reload.status
    assert_empty workflow_jobs
  ensure
    Workflows::AdmissionWorkflow.enqueue_after_transaction_commit = original_setting
  end

  test "a request rejected for another adapter can be retried after correcting it" do
    Workflows::AdmissionWorkflow.queue_adapter = :test
    request = enqueue_request(["manual:manual"])

    result = perform(request)

    assert_instance_of ArgumentError, result.unhandled_error
    assert_includes result.unhandled_error.message, "immediate GoodJob enqueue"
    assert_equal "failed", request.reload.status
    assert_empty Workflows::AdmissionWorkflow.queue_adapter.enqueued_jobs
    assert_empty workflow_jobs

    Workflows::AdmissionWorkflow.queue_adapter = :good_job
    GoodJob::Job.find(request.id).retry_job
    perform(request)

    assert_equal "finished", request.reload.status
    assert_equal request.workflow_job_id, workflow_jobs.sole.active_job_id
  end

  private

  def enqueue_request(arguments, class_name: Workflows::AdmissionWorkflow.name)
    request_id = Dashboard::DirectWorkflowEnqueuer.enqueue!(class_name:, arguments:, queue_name: "default", priority: 0)
    Dashboard::EnqueueRequest.find(request_id)
  end

  def perform(run)
    GoodJob::Job.find(run.id).perform(lock_id: nil)
  end

  def workflow_jobs
    GoodJob::Job.where(job_class: Workflows::AdmissionWorkflow.name)
  end
end
