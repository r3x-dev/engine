# frozen_string_literal: true

module R3x
  class RecurringTasksConfig
    extend R3x::Concerns::Logger

    class << self
      def schedule_all!
        cron = to_h
        stale_count = RecurringTask.transaction do
          stale_count = RecurringTask.workflow_tasks.where.not(key: cron.keys.map(&:to_s)).delete_all
          if cron.any?
            tasks = cron.map do |key, entry|
              {
                key: key.to_s,
                class_name: entry.fetch(:class),
                arguments: entry.fetch(:args),
                schedule: entry.fetch(:cron),
                queue_name: entry.fetch(:set).fetch(:queue),
              }
            end
            RecurringTask.upsert_all(tasks, unique_by: :key)
          end
          stale_count
        end

        cron.each do |key, entry|
          keys = Workflow::RecurringTaskKey.parse(key)
          tags = [
            R3x::Log.tag(R3x::Log::WORKFLOW_KEY_TAG, keys.fetch(:workflow_key)),
            R3x::Log.tag(R3x::Log::TRIGGER_KEY_TAG, keys.fetch(:trigger_key)),
          ]

          Rails.logger.tagged(*tags) do
            queue_name = entry.fetch(:set).fetch(:queue)
            logger.info "Scheduled recurring task class=#{entry.fetch(:class)} schedule=#{entry.fetch(:cron)} queue=#{queue_name}"
          end
        end

        logger.info "Scheduled #{cron.size} recurring tasks stale_removed=#{stale_count}"
        cron
      rescue => e
        logger.error "Recurring task scheduling failed error_class=#{e.class} error_message=#{e.message}"
        raise
      end

      def to_h
        Workflow::Registry.all.each_with_object({}) do |workflow_class, cron|
          workflow_class.schedulable_triggers.each do |trigger|
            key = Workflow::RecurringTaskKey.build(workflow_key: workflow_class.workflow_key, trigger_key: trigger.unique_key)
            queue_name = workflow_class.queue_name
            queue_name = ActiveJob::Base.default_queue_name if queue_name.is_a?(Proc)

            cron[key.to_sym] = {
              class: workflow_class.name,
              args: [trigger.unique_key],
              cron: schedule_for(trigger),
              set: { queue: queue_name },
            }
          end
        end
      end

      private

      def schedule_for(trigger)
        schedule = trigger.schedule
        parsed = Fugit.parse(schedule, multi: :fail)
        return schedule if parsed.zone

        zone = Time.find_zone!(Rails.application.config.time_zone).tzinfo.identifier
        "#{parsed.to_cron_s} #{zone}"
      end
    end
  end
end
