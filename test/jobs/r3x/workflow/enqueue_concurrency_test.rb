# frozen_string_literal: true

require "test_helper"
require_relative "../../../fixtures/workflows/admission_workflow/workflow"

class R3x::Workflow::EnqueueConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @original_adapter = Workflows::AdmissionWorkflow.queue_adapter
    Workflows::AdmissionWorkflow.queue_adapter = :solid_queue
    TestDbCleanup.clear_runtime_tables!
    SolidQueue::Semaphore.delete_all
    R3x::Workflow::Admission.delete_all
  end

  teardown do
    Workflows::AdmissionWorkflow.queue_adapter = @original_adapter
    TestDbCleanup.clear_runtime_tables!
    SolidQueue::Semaphore.delete_all
    R3x::Workflow::Admission.delete_all
  end

  test "concurrent repeats admit one initial workflow fragment" do
    workflow_job_id = SecureRandom.uuid
    serialized_request = R3x::Workflow::EnqueueJob.new(
      Workflows::AdmissionWorkflow.name, ["manual:manual"],
      workflow_job_id:, queue_name: "default", priority: 0
    ).serialize
    ready = Queue.new
    release = Queue.new
    failures = Queue.new
    threads = 2.times.map do
      Thread.new do # rubocop:disable ThreadSafety/NewThread -- Exercise real concurrent database connections.
        SolidQueue::Job.connection_pool.with_connection do |connection|
          ready << connection.object_id
          raise "Timed out waiting to start concurrent admissions" unless release.pop(timeout: 10)

          connection.transaction do
            if connection.adapter_name == "PostgreSQL"
              connection.execute("SET LOCAL lock_timeout = '5s'")
              connection.execute("SET LOCAL statement_timeout = '5s'")
            end

            ActiveJob::Base.execute(serialized_request.deep_dup)
          end
        end
      rescue => error
        failures << error
      end
    end
    connections = 2.times.map { ready.pop(timeout: 10) }

    assert_not_includes connections, nil
    assert_equal 2, connections.uniq.size

    2.times { release << true }

    threads.each { |thread| assert thread.join(10), "Admission did not finish within its database timeout" }

    assert_empty Array.new(failures.size) { failures.pop }
    assert_equal [workflow_job_id], R3x::Workflow::Admission.pluck(:workflow_job_id)

    workflow_jobs = SolidQueue::Job.where(class_name: Workflows::AdmissionWorkflow.name)

    assert_equal [workflow_job_id], workflow_jobs.pluck(:active_job_id)
    assert_equal :ready, workflow_jobs.sole.status
    assert_empty SolidQueue::BlockedExecution.all
  ensure
    2.times { release << true } if release
    threads&.each do |thread|
      thread.kill if thread.alive?
      thread.join(10)
    end
  end

  test "rollback during commit fails admission without leaving a receipt or workflow" do
    workflow_job_id = SecureRandom.uuid

    error = assert_raises(RuntimeError) do
      R3x::Workflow::EnqueueJob.perform_now(Workflows::AdmissionWorkflow.name, ["rollback_before_commit"], workflow_job_id:, queue_name: "default", priority: 0)
    end

    assert_includes error.message, "admission was rolled back"
    assert_empty R3x::Workflow::Admission.all
    assert_empty SolidQueue::Job.all
    assert_empty SolidQueue::Semaphore.all
  end
end
