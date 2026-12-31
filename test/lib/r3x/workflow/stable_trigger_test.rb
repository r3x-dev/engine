# frozen_string_literal: true

require "test_helper"
require_relative "../../../fixtures/workflows/stable_trigger_workflow/workflow"

module R3x
  module Workflow
    class StableTriggerTest < ActiveSupport::TestCase
      class Report < Workflows::StableTriggerWorkflow
        trigger :schedule, key: :daily, cron: "0 8 * * *", timezone: "UTC"
      end

      teardown do
        Report::EVENTS.clear
      end

      test "queued and resumed jobs survive schedule changes and trigger reordering" do
        Registry.stubs(:all).returns([Report])
        key = RecurringTasksConfig.schedule_all!.keys.fetch(0)
        trigger_key = Report.triggers.first.unique_key
        queued_payload = GoodJob::Job.enqueue(Report.new(trigger_key)).serialized_params
        started = Report.new(trigger_key)

        assert_raises(ActiveJob::Continuation::Interrupt) { started.perform(trigger_key) }
        resumed_payload = MultiJSON.parse(MultiJSON.generate(started.serialize))

        updated = Class.new(Workflows::StableTriggerWorkflow) do
          trigger :schedule, key: :weekly, cron: "0 10 * * 1"
          trigger :schedule, key: :daily, cron: "0 9 * * *", timezone: "Europe/Warsaw"
        end

        stub_const(StableTriggerTest, :Report, updated) do
          Registry.stubs(:all).returns([Report])
          task = RecurringTasksConfig.schedule_all!.fetch(key)

          assert_equal "0 9 * * * Europe/Warsaw", task.fetch(:cron)
          assert_equal [trigger_key], task.fetch(:args)

          resumed = ActiveJob::Base.deserialize(resumed_payload)

          assert_instance_of updated, resumed
          resumed.perform(*resumed_payload.fetch("arguments"))

          assert_equal %w[prepared delivered], Report::EVENTS.to_a

          pending = ActiveJob::Base.deserialize(queued_payload)

          assert_instance_of updated, pending
          assert_raises(ActiveJob::Continuation::Interrupt) { pending.perform(*queued_payload.fetch("arguments")) }
          pending = ActiveJob::Base.deserialize(MultiJSON.parse(MultiJSON.generate(pending.serialize)))
          pending.perform(trigger_key)

          assert_equal %w[prepared delivered prepared delivered], Report::EVENTS.to_a
        end
      end
    end
  end
end
