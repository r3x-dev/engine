# frozen_string_literal: true

module R3x
  module TriggerManager
    class Execution
      attr_reader :trigger, :workflow_key, :payload
      delegate :type, :manual?, :schedule?, :options, to: :trigger

      def initialize(trigger:, workflow_key:, payload: nil)
        @trigger = trigger
        @workflow_key = workflow_key
        @payload = payload
      end
    end
  end
end
