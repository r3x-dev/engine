# frozen_string_literal: true

module R3x
  module Workflow
    module Dsl
      extend ActiveSupport::Concern

      class_methods do
        def inherited(subclass)
          super
          subclass.declared_triggers = {}
          subclass._conditions = []
          subclass._completion_callbacks = []
        end

        def workflow_key
          name.demodulize.underscore
        end

        def trigger(type, **)
          trigger = Triggers.resolve(type).new(**)
          trigger.validate!(message_prefix: "Invalid trigger :#{type} for #{name}")

          key = trigger.unique_key
          raise ArgumentError, "Trigger with key '#{key}' already exists" if declared_triggers.key?(key)

          declared_triggers[key] = trigger
        end

        def condition(predicate, reason:)
          raise ArgumentError, "condition requires a predicate method name" if predicate.blank?
          raise ArgumentError, "condition requires a reason" if reason.blank?

          _conditions << Condition.new(predicate.to_sym, reason.to_s)
        end

        def retry_on_llm_error(attempts:, wait:)
          retry_on R3x::Client::Llm::TransientError, attempts:, wait: exponential_wait(wait)
        end

        def exponential_wait(initial_wait)
          ->(attempt) { initial_wait * (2**(attempt - 1)) }
        end

        def on_complete(&block)
          raise ArgumentError, "on_complete requires a block" unless block

          _completion_callbacks << block
        end

        # Returns all triggers, with a default Manual trigger if none declared
        def triggers
          declared_triggers.empty? ? [Triggers::Manual.new] : declared_triggers.values
        end

        # Returns only explicitly declared triggers that support cron scheduling
        # Note: Uses declared_triggers directly to exclude auto-generated Manual triggers
        def schedulable_triggers
          declared_triggers.values.select(&:schedule?)
        end

        # Returns explicitly declared triggers indexed by unique_key
        # Note: Uses declared_triggers directly to exclude auto-generated Manual triggers
        def triggers_by_key
          declared_triggers.dup
        end

        attr_accessor :_conditions
        attr_accessor :_completion_callbacks

        protected

        attr_accessor :declared_triggers
      end
    end
  end
end
