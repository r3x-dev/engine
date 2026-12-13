# frozen_string_literal: true

module R3x
  module Dashboard
    module Workflow
      class Catalog
        def all
          workflow_keys.map { |workflow_key| build_entry(workflow_key) }
        end

        def find!(workflow_key)
          workflow_key = workflow_key.to_s
          return build_entry(workflow_key) if workflow_keys.include?(workflow_key)

          raise ::Dashboard::Schedules::Unavailable if ::Dashboard::Schedules.unavailable

          raise KeyError, "Unknown workflow '#{workflow_key}'"
        end

        def workflow_keys
          @workflow_keys ||= (recurring_tasks_by_workflow_key.keys | observed_class_names_to_keys.values).sort
        end

        def recurring_tasks_for(workflow_key)
          recurring_tasks_by_workflow_key.fetch(workflow_key.to_s, [])
        end

        def class_names_for(workflow_key)
          class_names_by_workflow_key.fetch(workflow_key.to_s, [])
        end

        def class_names_to_keys
          @class_names_to_keys ||= recurring_task_class_names_to_keys.merge(observed_class_names_to_keys)
        end

        # A retained request can outlive the last run of a manual-only workflow.
        def workflow_key_for(class_name)
          return unless class_name.to_s.start_with?("Workflows::")

          class_name.demodulize.underscore
        end

        private

        def build_entry(workflow_key)
          {
            class_name: class_names_for(workflow_key).first,
            trigger_count: recurring_tasks_for(workflow_key).size,
            workflow_key:,
            title: workflow_key.titleize,
          }
        end

        def recurring_tasks_by_workflow_key
          @recurring_tasks_by_workflow_key ||= ::Dashboard::Schedules.all.group_by(&:workflow_key)
        end

        def recurring_task_class_names_to_keys
          @recurring_task_class_names_to_keys ||= ::Dashboard::Schedules.all.to_h { |task| [task.class_name, task.workflow_key] }
        end

        def class_names_by_workflow_key
          @class_names_by_workflow_key ||= class_names_to_keys.each_with_object(
            Hash.new { |hash, key| hash[key] = [] },
          ) do |(class_name, workflow_key), mapping|
            mapping[workflow_key] << class_name
          end
        end

        def observed_class_names_to_keys
          @observed_class_names_to_keys ||= ::Dashboard::Run
            .direct_workflows
            .distinct
            .pluck(:job_class)
            .each_with_object({}) do |class_name, mapping|
              workflow_key = workflow_key_for(class_name)
              next if workflow_key.blank?

              mapping[class_name] = workflow_key
            end
        end
      end
    end
  end
end
