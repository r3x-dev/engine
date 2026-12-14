# frozen_string_literal: true

module R3x
  module Dashboard
    class WorkflowRunRequestsController < ApplicationController
      def show
        @request = ::Dashboard::EnqueueRequest.admissions.includes(:waiting_claim).find(params[:id])
        raise ActiveRecord::RecordNotFound unless @request.workflow_key == params[:workflow_key]

        run = @request.workflow_run

        respond_to do |format|
          format.html do
            if run
              redirect_to workflow_run_path(run.id)
            else
              @workflow_key = Workflow::Catalog.new.class_names_to_keys[@request.workflow_class_name]
              @workflow_path = workflow_path(@workflow_key) if @workflow_key
            end
          end
          format.json do
            state = { status: @request.status }
            state[:run_url] = workflow_run_path(run.id) if run
            render json: state
          end
        end
      end
    end
  end
end
