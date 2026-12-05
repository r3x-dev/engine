# frozen_string_literal: true

class CreateR3xWorkflowAdmissions < ActiveRecord::Migration[8.1]
  def change
    create_table :r3x_workflow_admissions do |t|
      t.string :workflow_job_id, null: false
      t.datetime :created_at, null: false

      t.index :workflow_job_id, unique: true
    end
  end
end
