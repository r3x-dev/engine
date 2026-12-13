# frozen_string_literal: true

module R3x
  module Dashboard
    class ApplicationController < R3x::WebController
      layout "r3x/dashboard"

      helper_method :logs_configured?

      rescue_from KeyError, ActiveRecord::RecordNotFound, with: :render_not_found

      rescue_from ::Dashboard::Schedules::Unavailable do
        render plain: "Schedules unavailable. Please try again later.", status: :service_unavailable
      end

      private

      def logs_configured?
        Logs.configured?
      end

      def load_workflow_show(workflow_key)
        @workflow = Workflow::Summaries.new.find!(workflow_key)
        @runs = Workflow::Runs.new(workflow_key:, limit: 10).all
        @latest_failure = Workflow::Runs.new(workflow_key:, status: "failed", limit: 1).all.first
        class_names = Workflow::Catalog.new.class_names_for(workflow_key)
        @enqueue_requests = ::Dashboard::EnqueueRequest.for_workflow(class_names)
          .includes(:waiting_claim).order(created_at: :desc, id: :desc).limit(10)
      end

      def render_not_found
        head :not_found
      end
    end
  end
end
