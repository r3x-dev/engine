# frozen_string_literal: true

module RuboCop
  module Cop
    module R3x
      # Delivery clients must be constructible without credentials in dry-run mode.
      class NoSecureFetchInInitialize < Base
        MSG = "Validate the env name in initialize and fetch the value on use, or document why this client needs it at construction."
        RESTRICT_ON_SEND = [:secure_fetch].freeze

        def_node_matcher :env_secure_fetch?, <<~PATTERN
          (send (const {nil? (const {nil? cbase} :R3x)} :Env) :secure_fetch ...)
        PATTERN

        def on_send(node)
          return unless env_secure_fetch?(node)

          if node.receiver.namespace.nil?
            return unless node.each_ancestor(:module, :class).any? { |scope| scope.identifier.const_name == "R3x" }
          end

          enclosing = node.each_ancestor(:def, :defs, :class, :module, :sclass).first
          return unless enclosing&.def_type? && enclosing.method_name == :initialize

          add_offense(enclosing.loc.name)
        end
      end
    end
  end
end
