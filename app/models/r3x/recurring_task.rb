# frozen_string_literal: true

module R3x
  class RecurringTask < ApplicationRecord
    self.table_name = "r3x_recurring_tasks"

    scope :workflow_tasks, -> { where("key LIKE ?", Workflow::RecurringTaskKey::PATTERN).order(:key) }
  end
end
