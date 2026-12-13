# frozen_string_literal: true

module R3x
  module Dashboard
    module Workflow
      class RunCounts
        def running_count
          direct_runs.for_status("running").count
        end

        def recent_activity_count(window:)
          return 0 if direct_class_names.empty?

          now = Time.current
          direct_runs.active_during(window.ago(now)..now).count
        end

        private

        def direct_runs
          @direct_runs ||= ::Dashboard::Run.dashboard_visible(direct_class_names)
        end

        def direct_class_names
          @direct_class_names ||= Workflow::Catalog.new.class_names_to_keys.keys
        end
      end
    end
  end
end
