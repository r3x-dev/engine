# frozen_string_literal: true

module R3x
  module Dashboard
    class WorkflowRunsController < ApplicationController
      def index
        @workflow_filter = params[:workflow].presence
        @status_filter = params[:status].presence
        @activity_filter = "24h" if params[:activity] == "24h"
        @page_number = params[:page].to_s.to_i.clamp(1, 2**31 - 1)
        @workflow_options = Workflow::Catalog.new.all
        @statuses = Workflow::Runs.statuses
        history = Workflow::Runs.new(workflow_key: @workflow_filter, status: @status_filter)
        page = history.page(@page_number, recent_activity: @activity_filter.present?)
        @runs = page.fetch(:runs)
        @has_older_runs = page.fetch(:older)
      end

      def show
        @run = Workflow::Runs.new.find!(params[:id], with_schedule: request.format.html?)

        respond_to do |format|
          format.html { @logs = Logs.run_logs(@run) if Logs.enabled? }
          format.json { render json: @run.slice(:status, :resumptions) }
        end
      end

      def create
        enqueuer = Workflow::RunEnqueuer.new(workflow_key: params[:workflow_key], trigger_key: params[:trigger_key])
        request_id = enqueuer.enqueue!

        redirect_to workflow_run_request_path(workflow_key: enqueuer.request_workflow_key, id: request_id), status: :see_other
      rescue ::Dashboard::Run::EnqueueError
        @enqueue_failed = true
        load_workflow_show(params[:workflow_key])
        render "r3x/dashboard/workflows/show", status: :internal_server_error
      end

      def rerun
        run = Workflow::Runs.new.find_for_rerun!(params[:id])
        workflow_key = run.fetch(:workflow_key)
        request_id = ::Dashboard::Run.enqueue_direct!(**run.except(:workflow_key))

        redirect_to workflow_run_request_path(workflow_key:, id: request_id), status: :see_other
      rescue ::Dashboard::Run::EnqueueError
        render :rerun, status: :internal_server_error
      end
    end
  end
end
