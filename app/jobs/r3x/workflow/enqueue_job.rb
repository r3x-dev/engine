# frozen_string_literal: true

module R3x
  module Workflow
    # Web-only processes do not load workflow packs, so they queue this request.
    # Workers enqueue the real workflow class to apply its callbacks and concurrency
    # limits; a placeholder class with the same name would bypass those settings.
    class EnqueueJob < ApplicationJob
      self.queue_adapter = :good_job

      def perform(class_name, arguments, workflow_job_id:, queue_name:, priority:)
        run = GoodJob::Job.where(id: workflow_job_id, active_job_id: workflow_job_id, job_class: class_name)
        return if run.exists?

        admitted = GoodJob::Job.transaction(requires_new: true) do
          job = build_workflow(class_name, arguments)
          job.job_id = workflow_job_id
          job.queue_name = queue_name if queue_name.present?
          job.priority = priority unless priority.nil?

          # A callback can roll back the insert without clearing Active Job's success flags.
          unless job.enqueue && job.provider_job_id == workflow_job_id && run.exists?
            raise "Workflow enqueue was aborted or discarded for #{class_name}"
          end
          true
        end

        raise "Workflow admission was rolled back" unless admitted
      end

      private

      def build_workflow(class_name, arguments)
        workflow_class = class_name.constantize
        unless workflow_class < R3x::Workflow::Base
          raise ArgumentError, "Not a workflow class: #{class_name}"
        end

        adapter = workflow_class.queue_adapter
        unless adapter.is_a?(GoodJob::Adapter) && !adapter.execute_inline? && !workflow_class.enqueue_after_transaction_commit
          raise ArgumentError, "Workflow admission requires immediate GoodJob enqueue for #{class_name}"
        end

        positional_arguments = Array(arguments).dup
        keyword_arguments = positional_arguments.last.is_a?(Hash) ? positional_arguments.pop.transform_keys(&:to_sym) : {}
        Executor.new(workflow_class:, trigger_key: positional_arguments.first).resolve_trigger
        workflow_class.new(*positional_arguments, **keyword_arguments)
      end
    end
  end
end
