# frozen_string_literal: true

module R3x
  class RecurringTasksConfig
    extend R3x::Concerns::Logger

    class << self
      def schedule_all!
        cron = to_h
        GoodJobSchema.verify_cron!
        stale_count = sync_dashboard!(dashboard_tasks(cron))

        cron.each do |key, entry|
          keys = Workflow::RecurringTaskKey.parse(key)
          tags = [
            R3x::Log.tag(R3x::Log::WORKFLOW_KEY_TAG, keys.fetch(:workflow_key)),
            R3x::Log.tag(R3x::Log::TRIGGER_KEY_TAG, keys.fetch(:trigger_key)),
          ]

          Rails.logger.tagged(*tags) do
            queue_name = queue_name_for(entry)
            logger.info "Scheduled recurring task class=#{entry.fetch(:class)} schedule=#{entry.fetch(:cron)} queue=#{queue_name}"
          end
        end

        logger.info "Scheduled #{cron.size} recurring tasks stale_removed=#{stale_count || "unknown"}"
        cron
      rescue => e
        logger.error "Recurring task scheduling failed error_class=#{e.class} error_message=#{e.message}"
        raise
      end

      def to_h
        Workflow::Registry.all.each_with_object({}) do |workflow_class, cron|
          workflow_class.schedulable_triggers.each do |trigger|
            key = Workflow::RecurringTaskKey.build(workflow_key: workflow_class.workflow_key, trigger_key: trigger.unique_key)
            entry = {
              class: workflow_class.name,
              args: [trigger.unique_key],
              cron: schedule_for(trigger),
            }
            entry[:set] = { queue: ActiveJob::Base.default_queue_name } if workflow_class.queue_name.is_a?(Proc)
            cron[key.to_sym] = entry
          end
        end
      end

      private

      def queue_name_for(entry)
        workflow_class = entry.fetch(:class).constantize
        queue = entry.dig(:set, :queue)
        queue ? workflow_class.queue_name_from_part(queue) : workflow_class.queue_name
      end

      def dashboard_tasks(cron)
        cron.map do |key, entry|
          {
            key: key.to_s,
            class_name: entry.fetch(:class),
            arguments: entry.fetch(:args),
            schedule: entry.fetch(:cron),
            queue_name: queue_name_for(entry),
          }
        end
      end

      def sync_dashboard!(tasks)
        RecurringTask.transaction(requires_new: true) do
          stale_count = RecurringTask.workflow_tasks.where.not(key: tasks.pluck(:key)).delete_all
          RecurringTask.upsert_all(tasks, unique_by: :key) if tasks.any?
          stale_count
        end
      rescue ActiveRecord::ConnectionFailed
        raise
      rescue ActiveRecord::StatementInvalid, ActiveModel::UnknownAttributeError, ArgumentError => error
        # A missing unique index makes upsert_all raise ArgumentError before issuing SQL.
        raise if error.is_a?(ArgumentError) && error.message != "No unique index found for key"

        logger.error "Dashboard schedule sync failed error_class=#{error.class} error_message=#{error.message}"
        GoodJobSchema.verify_cron!
        nil
      end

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
