# frozen_string_literal: true

module TestDbCleanup
  extend self

  def clear_runtime_tables!
    SolidQueue::BlockedExecution.delete_all
    SolidQueue::ClaimedExecution.delete_all
    SolidQueue::FailedExecution.delete_all
    SolidQueue::RecurringExecution.delete_all
    SolidQueue::ReadyExecution.delete_all
    SolidQueue::ScheduledExecution.delete_all
    SolidQueue::Job.delete_all
    SolidQueue::Process.delete_all
    SolidQueue::RecurringTask.delete_all
  end
end
