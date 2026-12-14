# frozen_string_literal: true

module R3x
  class RecurringTask < Data.define(:key, :class_name, :schedule, :queue_name, :priority)
    def initialize(key:, **attributes)
      @keys = Workflow::RecurringTaskKey.parse(key)
      super(key:, **attributes)
    end

    def workflow_key
      @keys.fetch(:workflow_key)
    end

    def trigger_key
      @keys.fetch(:trigger_key)
    end

    def arguments
      [trigger_key]
    end
  end
end
