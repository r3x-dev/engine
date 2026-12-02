# frozen_string_literal: true

module R3x
  module Dashboard
    module Workflow
      class LogicalRun
        def initialize(job:, workflow_key:, recurring_task: nil)
          @job = job
          @workflow_key = workflow_key
          @recurring_task = recurring_task
        end

        def to_h(include_error_details: false)
          summary(include_error_details:).merge(
            active_job_id: job.active_job_id,
            enqueued_at: job.created_at,
            finished_at: (job.status == "finished") ? job.finished_at : nil,
            known_workflow: true,
            scheduled_at: job.scheduled_at,
            started_at: job.started_at,
            trigger_key: job.trigger_key,
            trigger_payload: job.trigger_payload,
            trigger_schedule: recurring_task&.schedule,
            workflow_title: workflow_key.titleize,
          )
        end

        def summary(include_error_details: false)
          {
            class_name: job.class_name,
            error: include_error_details ? job.failure_details : job.failure,
            job_id: job.id,
            priority: job.priority,
            queue_name: job.queue_name,
            recorded_at: job.recorded_at,
            resumptions: job.observed_resumptions,
            status: job.status,
            workflow_key:,
          }
        end

        def rerun_options
          raise KeyError, "Workflow run is not failed" unless job.status == "failed"

          # GoodJob updates the job row on retry, but each execution keeps its input.
          params = job.executions.order(:created_at, :id).pick(:serialized_params) || job.serialized_params

          {
            workflow_key:,
            class_name: job.class_name,
            arguments: params.fetch("arguments"),
            queue_name: params.fetch("queue_name").presence || GoodJob::Job::DEFAULT_QUEUE_NAME,
            priority: params.fetch("priority") || GoodJob::Job::DEFAULT_PRIORITY,
          }
        end

        private

        attr_reader :job, :recurring_task, :workflow_key
      end
    end
  end
end
