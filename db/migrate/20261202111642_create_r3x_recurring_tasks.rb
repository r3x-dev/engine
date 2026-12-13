# frozen_string_literal: true

class CreateR3xRecurringTasks < ActiveRecord::Migration[8.1]
  def change
    create_table :r3x_recurring_tasks do |t|
      t.string :key, null: false, index: { unique: true }
      t.string :class_name, null: false
      t.jsonb :arguments, null: false
      t.string :schedule, null: false
      t.string :queue_name
      t.integer :priority
      t.timestamps
    end
  end
end
