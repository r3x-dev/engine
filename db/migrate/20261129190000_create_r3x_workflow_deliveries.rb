# frozen_string_literal: true

class CreateR3xWorkflowDeliveries < ActiveRecord::Migration[8.1]
  def change
    create_table :r3x_workflow_deliveries do |t|
      t.string :key, null: false
      t.json :response
      t.timestamps

      t.index :key, unique: true
    end
  end
end
