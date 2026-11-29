# frozen_string_literal: true

module R3x
  module Workflow
    class Delivery < ApplicationRecord
      self.table_name = "r3x_workflow_deliveries"

      validates :key, presence: true

      def self.record!(key:)
        with_connection do |connection|
          raise "Delivery claims must commit before sending; call outside a transaction" if connection.transaction_open?
        end

        delivery = create_or_find_by!(key:)
        return delivery.response! unless delivery.previously_new_record?

        response = yield delivery
        raise "Delivery response must be a Hash" unless response.is_a?(Hash)

        # The row ID owns this attempt; a replacement must not be overwritten.
        # rubocop:disable Rails/SkipsModelValidations -- Confirm only the owned pending attempt atomically.
        updated = where(id: delivery.id, response: nil).update_all(response:, updated_at: Time.current)
        # rubocop:enable Rails/SkipsModelValidations
        raise "Delivery claim was lost for #{key}; reconcile before retrying" unless updated == 1

        response
      end

      def response!
        raise "Pending delivery for #{key}; reconcile before retrying" if response.nil?
        raise "Invalid saved delivery response for #{key}" unless response.is_a?(Hash)

        response
      end

      # Release only when the provider confirms that no delivery took place.
      def release!
        deleted = self.class.where(id:, response: nil).delete_all
        raise "Delivery claim was lost for #{key}; reconcile before retrying" unless deleted == 1
      end
    end
  end
end
