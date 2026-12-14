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
          @workflow_keys ||= class_names_to_keys.values.uniq.sort
        end

        def recurring_tasks_for(workflow_key)
          recurring_tasks_by_workflow_key.fetch(workflow_key.to_s, [])
        end

        def class_names_for(workflow_key)
          class_names_by_workflow_key.fetch(workflow_key.to_s, [])
        end

        def class_names_to_keys
          @class_names_to_keys ||= begin
            mapping = ::Dashboard::Schedules.all.to_h { |task| [task.class_name, task.workflow_key] }
            ::Dashboard::Run.direct_workflows.distinct.pluck(:job_class).each do |class_name|
              key = ::Dashboard::Run.key_from_class_name(class_name)
              mapping[class_name] ||= key if key.present?
            end
            mapping
          end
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

        def class_names_by_workflow_key
          @class_names_by_workflow_key ||= class_names_to_keys.each_with_object(
            Hash.new { |hash, key| hash[key] = [] },
          ) do |(class_name, workflow_key), mapping|
            mapping[workflow_key] << class_name
          end
        end
      end
    end
  end
end
