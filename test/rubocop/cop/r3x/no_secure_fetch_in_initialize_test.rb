# frozen_string_literal: true

require "test_helper"
require "rubocop"
require_relative "../../../../.rubocop/cop/r3x/no_secure_fetch_in_initialize"

module RuboCop
  module Cop
    module R3x
      class NoSecureFetchInInitializeTest < ActiveSupport::TestCase
        test "flags direct credential reads in a client constructor" do
          ["R3x::Env", "::R3x::Env", "Env"].each do |receiver|
            offenses = investigate(<<~RUBY)
              module R3x
                class Client::Example
                  def initialize(key)
                    @url = #{receiver}.secure_fetch(key, prefix: "URL_")
                  end
                end
              end
            RUBY
            assert_equal [3], offenses.map(&:line), receiver
          end
        end

        test "allows validating a name at construction and reading credentials at delivery" do
          assert_empty investigate(<<~RUBY)
            def initialize(key)
              Env.secure_fetch(key, prefix: "URL_")
              @key = R3x::Env.validated_key(key, prefix: "URL_")
            end

            def deliver
              R3x::Env.secure_fetch(@key, prefix: "URL_")
            end
          RUBY
        end

        private

        def investigate(source)
          config = RuboCop::Config.new("R3x/NoSecureFetchInInitialize" => { "Enabled" => true })
          cop = NoSecureFetchInInitialize.new(config)
          RuboCop::Cop::Commissioner.new([cop]).investigate(RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f)).offenses
        end
      end
    end
  end
end
