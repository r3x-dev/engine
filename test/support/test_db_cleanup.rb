# frozen_string_literal: true

module TestDbCleanup
  extend self

  def clear_runtime_tables!
    GoodJob::ConcurrencyClaim.delete_all
    GoodJob::Execution.delete_all
    GoodJob::Job.delete_all
    R3x::RecurringTask.delete_all
  end
end
