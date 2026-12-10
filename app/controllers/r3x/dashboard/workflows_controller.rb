# frozen_string_literal: true

module R3x
  module Dashboard
    class WorkflowsController < ApplicationController
      def index
        summaries = Workflow::Summaries.new(sort: params[:sort], direction: params[:direction])

        @direction = summaries.direction
        @sort = summaries.sort
        @workflows = summaries.all
      end

      def show
        load_workflow_show(params[:workflow_key])
      end
    end
  end
end
