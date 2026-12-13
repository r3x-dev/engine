# frozen_string_literal: true

module R3x
  module Dashboard
    class WorkflowRunRequestsController < ApplicationController
      def show
        @request = ::Dashboard::EnqueueRequest.admissions.includes(:waiting_claim).find(params[:id])
        catalog = Workflow::Catalog.new
        @workflow_key = catalog.workflow_key_for(@request.workflow_class_name)
        raise ActiveRecord::RecordNotFound unless @workflow_key == params[:workflow_key]

        run = @request.workflow_run

        respond_to do |format|
          format.html do
            if run
              redirect_to workflow_run_path(run.id)
            elsif catalog.workflow_keys.include?(@workflow_key)
              @workflow_path = workflow_path(@workflow_key)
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
