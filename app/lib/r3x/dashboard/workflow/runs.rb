# frozen_string_literal: true

module R3x
  module Dashboard
    module Workflow
      class Runs
        DEFAULT_LIMIT = 50

        def self.statuses
          ::Dashboard::Run::STATUSES
        end

        def initialize(workflow_key: nil, status: nil, limit: DEFAULT_LIMIT)
          @workflow_key = workflow_key.presence
          @status = status.presence&.to_s
          @limit = limit.to_i.positive? ? limit.to_i : DEFAULT_LIMIT
        end

        def all
          ::Dashboard::Run.recent(limit:, class_names: relevant_class_names, status:)
            .with_first_attempt.includes(:waiting_claim)
            .filter_map { |job| build_logical_run(job)&.to_h }
        end

        def find!(job_id)
          find_logical_run!(job_id).to_h(include_error_details: true)
        end

        def find_for_rerun!(job_id)
          find_logical_run!(job_id).rerun_options
        end

        private

        attr_reader :limit, :status, :workflow_key

        def find_logical_run!(job_id)
          job = ::Dashboard::Run.with_first_attempt.find(job_id)
          build_logical_run(job) || raise(KeyError, "Unknown workflow run '#{job_id}'")
        rescue ActiveRecord::RecordNotFound
          raise KeyError, "Unknown workflow run '#{job_id}'"
        end

        def build_logical_run(job)
          resolved_workflow_key = class_names_to_keys[job.class_name]
          return if resolved_workflow_key.blank?

          recurring_task = recurring_task_for(workflow_key: resolved_workflow_key, trigger_key: job.trigger_key)
          Workflow::LogicalRun.new(job:, workflow_key: resolved_workflow_key, recurring_task:)
        end

        def recurring_task_for(workflow_key:, trigger_key:)
          return if trigger_key.blank?

          recurring_tasks_by_workflow_and_trigger_key.dig(workflow_key, trigger_key)
        end

        def recurring_tasks_by_workflow_and_trigger_key
          @recurring_tasks_by_workflow_and_trigger_key ||= ::Dashboard::RecurringTask
            .workflow_tasks
            .to_a
            .each_with_object(Hash.new { |hash, key| hash[key] = {} }) do |task, mapping|
              mapping[task.workflow_key][task.trigger_key] ||= task
            end
        end

        def catalog
          @catalog ||= Workflow::Catalog.new
        end

        def class_names_to_keys
          @class_names_to_keys ||= catalog.class_names_to_keys
        end

        def relevant_class_names
          workflow_key.present? ? catalog.class_names_for(workflow_key) : class_names_to_keys.keys
        end
      end
    end
  end
end
