# frozen_string_literal: true

module RuboCop
  module Cop
    module R3x
      # Enforces Rails predicate assertions for zero-argument predicates.
      class AssertNotPredicate < Base
        MSG = "Use `assert_not_predicate(object, :predicate?)` for a zero-argument predicate."
        RESTRICT_ON_SEND = %i[assert_not].freeze

        def_node_matcher :negated_predicate?, <<~PATTERN
          (send nil? :assert_not (send !nil? #predicate_method?) ...)
        PATTERN

        def on_send(node)
          add_offense(node) if negated_predicate?(node)
        end

        private

        def predicate_method?(name)
          name.end_with?("?")
        end
      end
    end
  end
end
