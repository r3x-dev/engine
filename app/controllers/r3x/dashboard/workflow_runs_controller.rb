# frozen_string_literal: true

module R3x
  module Dashboard
    class WorkflowRunsController < ApplicationController
      def index
        @workflow_filter = params[:workflow].presence
        @status_filter = params[:status].presence
        @workflow_options = Workflow::Catalog.new.all
        @statuses = Workflow::Runs.statuses
        @runs = Workflow::Runs.new(workflow_key: @workflow_filter, status: @status_filter).all
      end

      def show
        @run = Workflow::Runs.new.find!(params[:id])

        respond_to do |format|
          format.html { @logs = Logs.run_logs(@run) if Logs.enabled? }
          format.json { render json: { status: @run.fetch(:status) } }
        end
      end

      def create
        request_id = Workflow::RunEnqueuer.new(workflow_key: params[:workflow_key], trigger_key: params[:trigger_key]).enqueue!

        redirect_to workflow_run_request_path(workflow_key: params[:workflow_key], id: request_id), status: :see_other
      rescue ::Dashboard::Run::EnqueueError
        render_enqueue_failure(params[:workflow_key])
      end

      def rerun
        run = Workflow::Runs.new.find_for_rerun!(params[:id])
        workflow_key = run.fetch(:workflow_key)
        arguments = ActiveJob::Arguments.deserialize(run.fetch(:arguments))
        request_id = ::Dashboard::Run.enqueue_direct!(**run.except(:workflow_key, :arguments), arguments:)

        redirect_to workflow_run_request_path(workflow_key:, id: request_id), status: :see_other
      rescue ::Dashboard::Run::EnqueueError, ActiveJob::DeserializationError
        render_enqueue_failure(workflow_key)
      end

      private

      def render_enqueue_failure(workflow_key)
        @enqueue_failed = true
        load_workflow_show(workflow_key)
        render "r3x/dashboard/workflows/show", status: :internal_server_error
      end
    end
  end
end
