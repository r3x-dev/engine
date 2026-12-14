# frozen_string_literal: true

module R3x
  module Dashboard
    module Workflow
      class RunEnqueuer
        attr_reader :request_workflow_key

        def initialize(workflow_key:, trigger_key:)
          @workflow_key = workflow_key.to_s
          @trigger_key = trigger_key.presence&.to_s
        end

        def enqueue!
          catalog = Workflow::Catalog.new
          tasks = catalog.recurring_tasks_for(workflow_key)
          raise ::Dashboard::Schedules::Unavailable if ::Dashboard::Schedules.unavailable

          if trigger_key
            task = tasks.find { |entry| entry.trigger_key == trigger_key }
            raise KeyError, "Unknown trigger '#{trigger_key}'" unless task
          else
            task = tasks.first
            last_run = ::Dashboard::Run.recent(limit: 1, class_names: catalog.class_names_for(workflow_key)).first
          end

          target = task || last_run || raise(KeyError, "Unknown workflow '#{workflow_key}'")
          @request_workflow_key = ::Dashboard::Run.key_from_class_name(target.class_name)
          ::Dashboard::Run.enqueue_direct!(
            class_name: target.class_name,
            arguments: trigger_key ? task.arguments : [],
            queue_name: target.queue_name,
            priority: target.priority || last_run&.priority,
          )
        end

        private

        attr_reader :trigger_key, :workflow_key
      end
    end
  end
end
