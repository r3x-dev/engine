# frozen_string_literal: true

module R3x
  module Dashboard
    class ApplicationController < R3x::WebController
      layout "r3x/dashboard"

      helper_method :finished_runs_retention_label, :logs_configured?

      rescue_from KeyError, ActiveRecord::RecordNotFound, with: :render_not_found

      private

      def finished_runs_retention_label
        duration = Rails.configuration.solid_queue.clear_finished_jobs_after
        return "unknown" unless duration.respond_to?(:parts)

        parts = duration.parts
        return "unknown" if parts.blank?

        parts.map { |unit, value| "#{value} #{unit.to_s.pluralize(value)}" }.to_sentence
      end

      def logs_configured?
        Logs.configured?
      end

      def load_workflow_show(workflow_key)
        @workflow = Workflow::Summaries.new.find!(workflow_key)
        @runs = Workflow::Runs.new(workflow_key:, limit: 10).all
        @latest_failure = Workflow::Runs.new(workflow_key:, status: "failed", limit: 1).all.first
        class_names = Workflow::Catalog.new.class_names_for(workflow_key)
        @enqueue_requests = ::Dashboard::EnqueueRequest.for_workflow(class_names)
          .with_execution_associations.order(created_at: :desc, id: :desc).limit(10)
      end

      def render_not_found
        head :not_found
      end
    end
  end
end
