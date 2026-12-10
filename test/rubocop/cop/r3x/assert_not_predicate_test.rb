# frozen_string_literal: true

require "test_helper"
require "rubocop"
require_relative "../../../../.rubocop/cop/r3x/assert_not_predicate"

module RuboCop
  module Cop
    module R3x
      class AssertNotPredicateTest < ActiveSupport::TestCase
        test "flags a negated zero-argument predicate with or without an assertion message" do
          ["assert_not model.valid?", 'assert_not model.valid?, "Expected invalid model"'].each do |source|
            assert_equal 1, investigate(source).size, source
          end
        end

        test "allows other negative assertions and predicates requiring arguments" do
          ["assert_not_predicate model, :valid?", "assert_not model.valid", "assert_not model.valid?(:update)", "assert_not model&.valid?"].each do |source|
            assert_empty investigate(source), source
          end
        end

        private

        def investigate(source)
          config = RuboCop::Config.new("R3x/AssertNotPredicate" => { "Enabled" => true })
          cop = AssertNotPredicate.new(config)
          RuboCop::Cop::Commissioner.new([cop]).investigate(RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f)).offenses
        end
      end
    end
  end
end
