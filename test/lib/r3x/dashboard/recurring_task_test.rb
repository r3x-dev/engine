# frozen_string_literal: true

require "test_helper"

class R3x::RecurringTaskTest < ActiveSupport::TestCase
  test "combined Puma reads GoodJob in process without loading a remote catalog" do
    class_name = DashboardTestWorkflows.ensure_class("Clock")
    cron = { "workflow:clock:schedule:daily": {
      class: class_name, cron: "0 7 * * * UTC", set: { queue: "reports" }
    } }
    GoodJob.configuration.stubs(:cron).returns(cron)

    task = Dashboard::Schedules.all.fetch(0)

    assert_equal "clock", task.workflow_key
    assert_equal "schedule:daily", task.trigger_key
    assert_equal ["schedule:daily"], task.arguments
    assert_equal class_name, task.class_name
    assert_equal "reports", task.queue_name
  end
end
