# frozen_string_literal: true

module Workflows
  module Test
  end
end

module DashboardTestWorkflows
  extend self

  def stub_schedule(key:, class_name:, schedule:, queue_name: "default", priority: nil)
    @dashboard_cron ||= {}
    @dashboard_cron[key.to_sym] = { class: class_name, cron: schedule, set: { queue: queue_name, priority: } }
    GoodJob.configuration.stubs(:cron).returns(@dashboard_cron)
  end

  def ensure_class(name)
    return "Workflows::Test::#{name}" if Workflows::Test.const_defined?(name, false)

    Workflows::Test.const_set(name, Class.new(R3x::TestSupport::DashboardWorkflowJob))
    "Workflows::Test::#{name}"
  end
end
