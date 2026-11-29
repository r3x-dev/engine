# frozen_string_literal: true

module R3x
  module Workflow
    # Web-only processes do not load workflow packs, so they queue this request.
    # Workers enqueue the real workflow class to apply its callbacks and concurrency
    # limits; a placeholder class with the same name would bypass those settings.
    class EnqueueJob < ApplicationJob
      def perform(class_name, arguments, workflow_job_id:, queue_name:, priority:)
        Admission.admit!(workflow_job_id) do
          workflow_class = class_name.constantize
          unless workflow_class < R3x::Workflow::Base
            raise ArgumentError, "Not a workflow class: #{class_name}"
          end

          unless workflow_class.queue_adapter.is_a?(ActiveJob::QueueAdapters::SolidQueueAdapter) &&
              !workflow_class.enqueue_after_transaction_commit
            raise ArgumentError, "Workflow admission requires immediate Solid Queue enqueue for #{class_name}"
          end

          options = {}
          options[:queue] = queue_name if queue_name.present?
          options[:priority] = priority unless priority.nil?
          positional_arguments = Array(arguments).dup
          keyword_arguments = positional_arguments.last.is_a?(Hash) ? positional_arguments.pop.transform_keys(&:to_sym) : {}

          enqueued_job = workflow_class.new(*positional_arguments, **keyword_arguments)
          enqueued_job.job_id = workflow_job_id
          enqueued_job.enqueue(**options)

          unless enqueued_job.successfully_enqueued? && enqueued_job.provider_job_id.present? &&
              SolidQueue::Job.exists?(id: enqueued_job.provider_job_id, active_job_id: workflow_job_id)
            raise "Workflow enqueue was aborted or discarded for #{class_name}"
          end
        end
      end
    end
  end
end
