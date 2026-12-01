# frozen_string_literal: true

module RuboCop
  module Cop
    module R3x
      # Flags literal empty options on HTTPX.with. A block can use the session
      # for multiple requests and manage their connection lifetime.
      class AvoidEmptyHttpxOptions < Base
        MSG = "Use HTTPX directly when there are no shared options."
        RESTRICT_ON_SEND = %i[with].freeze

        def_node_matcher :empty_options_call?, <<~PATTERN
          (send (const {nil? cbase} :HTTPX) :with {(hash) (hash (pair (sym :headers) (hash)))})
        PATTERN

        def on_send(node)
          add_offense(node) if empty_options_call?(node) && !node.block_literal?
        end
      end
    end
  end
end
