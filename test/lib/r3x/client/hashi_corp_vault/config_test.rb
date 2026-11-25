# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class HashiCorpVault::ConfigTest < ActiveSupport::TestCase
      include VaultTestHelpers

      test "configured? returns true when both env vars are set" do
        with_env(
          "R3X_VAULT_ADDR"            => "https://vault.test",
          "R3X_VAULT_TOKEN"           => "test-token",
          "R3X_VAULT_AUTH_METHOD"     => nil,
          "R3X_VAULT_KUBERNETES_ROLE" => nil,
        ) do
          assert_predicate HashiCorpVault, :configured?
        end
      end

      test "configured? returns true when kubernetes auth is configured" do
        with_env(
          "R3X_VAULT_ADDR"            => "https://vault.test",
          "R3X_VAULT_TOKEN"           => nil,
          "R3X_VAULT_AUTH_METHOD"     => "kubernetes",
          "R3X_VAULT_KUBERNETES_ROLE" => "r3x",
        ) do
          assert_predicate HashiCorpVault, :configured?
        end
      end

      test "configured? returns false when VAULT_ADDR is missing" do
        with_env("R3X_VAULT_ADDR" => nil, "R3X_VAULT_TOKEN" => "test-token") do
          assert_not_predicate HashiCorpVault, :configured?
        end
      end

      test "configured? returns false when VAULT_TOKEN is missing" do
        with_env("R3X_VAULT_ADDR" => "https://vault.test", "R3X_VAULT_TOKEN" => nil) do
          assert_not_predicate HashiCorpVault, :configured?
        end
      end

      test "configured? returns false when env vars are blank" do
        with_env("R3X_VAULT_ADDR" => "", "R3X_VAULT_TOKEN" => "") do
          assert_not_predicate HashiCorpVault, :configured?
        end
      end

      test "configured? raises for unsupported auth method" do
        with_env("R3X_VAULT_ADDR" => "https://vault.test", "R3X_VAULT_TOKEN" => nil, "R3X_VAULT_AUTH_METHOD" => "kerberos") do
          error = assert_raises(ArgumentError) do
            HashiCorpVault.configured?
          end

          assert_equal 'Unsupported Vault auth method: "kerberos"', error.message
        end
      end
    end
  end
end
