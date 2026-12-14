# frozen_string_literal: true

module R3x
  module Workflow
    module ScheduleProbe
      def self.call(env)
        unless env["REQUEST_METHOD"] == "GET" && env["PATH_INFO"] == "/schedules"
          return GoodJob::ProbeServer::NotFoundApp.call(env)
        end

        body = MultiJSON.generate(RecurringTasksConfig.dashboard_tasks.map(&:to_h))
        [200, { "content-type" => "application/json", "cache-control" => "no-store" }, [body]]
      end
    end
  end
end
