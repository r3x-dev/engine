# frozen_string_literal: true

module R3x
  module Workflow
    module Boot
      extend self

      def load!
        PackLoader.load!
      end

      def load_and_schedule!
        load!
        GoodJob.configuration.options[:cron] = RecurringTasksConfig.schedule_all!
        Rails.configuration.good_job.enable_cron = true
      end
    end
  end
end
