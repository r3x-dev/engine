# frozen_string_literal: true

require "test_helper"

module R3x
  class Env::VaultTest < ActiveSupport::TestCase
    include VaultTestHelpers

    test "load_from_vault returns empty hash when vault is not configured" do
      with_env(
        "R3X_VAULT_ADDR"            => nil,
        "R3X_VAULT_TOKEN"           => nil,
        "R3X_VAULT_AUTH_METHOD"     => nil,
        "R3X_VAULT_KUBERNETES_ROLE" => nil,
      ) do
        assert_equal({}, Env.load_from_vault("secret/data/test"))
      end
    end

    test "load_from_vault rejects a reserved key before overwriting earlier environment variables" do
      with_env("R3X_VAULT_ADDR" => "https://vault.test", "R3X_VAULT_TOKEN" => "test-token", "GEMINI_API_KEY_TEST" => "original") do
        stub_request(:get, "https://vault.test/v1/secret/data/test")
          .with(headers: { "X-Vault-Token" => "test-token" })
          .to_return(
            status: 200,
            body: {
              data: {
                data: {
                  "GEMINI_API_KEY_TEST"     => "secret-value",
                  "R3X_DISCORD_WEBHOOK_URL" => "https://discord.example.test",
                },
              },
            }.to_json,
            headers: { "Content-Type" => "application/json" },
          )

        error = assert_raises(RuntimeError) do
          Env.load_from_vault("secret/data/test")
        end

        assert_match(/starts with reserved prefix/, error.message)
        assert_match(/R3X_DISCORD_WEBHOOK_URL/, error.message)
        assert_equal "original", Env.fetch!("GEMINI_API_KEY_TEST")
      end
    end

    test "load_from_vault loads secrets using kubernetes auth" do
      with_service_account_token("k8s-service-account-jwt") do |token_path|
        with_env(
          "R3X_VAULT_ADDR"                  => "https://vault.test",
          "R3X_VAULT_TOKEN"                 => nil,
          "R3X_VAULT_AUTH_METHOD"           => "kubernetes",
          "R3X_VAULT_KUBERNETES_ROLE"       => "r3x",
          "R3X_VAULT_KUBERNETES_TOKEN_PATH" => token_path,
          "GEMINI_API_KEY_TEST"             => nil,
        ) do
          stub_request(:post, "https://vault.test/v1/auth/kubernetes/login")
            .with(
              body: ->(body) { MultiJSON.parse(body) == { "role" => "r3x", "jwt" => "k8s-service-account-jwt" } },
            )
            .to_return(
              status: 200,
              body: {
                auth: {
                  client_token: "vault-k8s-token",
                  renewable: true,
                  policies: ["r3x-env-read"],
                },
              }.to_json,
              headers: { "Content-Type" => "application/json" },
            )

          stub_request(:get, "https://vault.test/v1/secret/data/test")
            .with(headers: { "X-Vault-Token" => "vault-k8s-token" })
            .to_return(
              status: 200,
              body: {
                data: {
                  data: {
                    "GEMINI_API_KEY_TEST" => true,
                  },
                },
              }.to_json,
              headers: { "Content-Type" => "application/json" },
            )

          assert_equal({ "GEMINI_API_KEY_TEST" => true }, Env.load_from_vault("secret/data/test"))
          assert_equal "true", Env.fetch!("GEMINI_API_KEY_TEST")
          Env.load_from_vault("secret/data/test")

          assert_requested :post, "https://vault.test/v1/auth/kubernetes/login", times: 1
          assert_requested :get, "https://vault.test/v1/secret/data/test", times: 2
        end
      end
    end

    test "load_from_vault raises for unsupported auth method" do
      with_env("R3X_VAULT_ADDR" => "https://vault.test", "R3X_VAULT_TOKEN" => nil, "R3X_VAULT_AUTH_METHOD" => "kerberos") do
        error = assert_raises(ArgumentError) do
          Env.load_from_vault("secret/data/test")
        end

        assert_equal 'Unsupported Vault auth method: "kerberos"', error.message
      end
    end

    test "load_from_vault raises when kubernetes auth is selected but incomplete" do
      with_env(
        "R3X_VAULT_ADDR"            => "https://vault.test",
        "R3X_VAULT_TOKEN"           => nil,
        "R3X_VAULT_AUTH_METHOD"     => "kubernetes",
        "R3X_VAULT_KUBERNETES_ROLE" => nil,
      ) do
        error = assert_raises(ArgumentError) do
          Env.load_from_vault("secret/data/test")
        end

        assert_equal "Missing R3X_VAULT_KUBERNETES_ROLE", error.message
      end
    end

    test "load_from_vault raises when kubernetes token file is missing" do
      with_env(
        "R3X_VAULT_ADDR"                  => "https://vault.test",
        "R3X_VAULT_TOKEN"                 => nil,
        "R3X_VAULT_AUTH_METHOD"           => "kubernetes",
        "R3X_VAULT_KUBERNETES_ROLE"       => "r3x",
        "R3X_VAULT_KUBERNETES_TOKEN_PATH" => "/tmp/does-not-exist-r3x-vault-token",
      ) do
        error = assert_raises(RuntimeError) do
          Env.load_from_vault("secret/data/test")
        end

        assert_match(/Vault Kubernetes service account token not found/, error.message)
      end
    end

    test "load_from_vault propagates Vault request/client errors" do
      with_env("R3X_VAULT_ADDR" => "https://vault.test", "R3X_VAULT_TOKEN" => "test-token") do
        stub_request(:get, "https://vault.test/v1/secret/data/test")
          .with(headers: { "X-Vault-Token" => "test-token" })
          .to_return(
            status: 500,
            body: { errors: ["internal error"] }.to_json,
            headers: { "Content-Type" => "application/json" },
          )

        error = assert_raises(RuntimeError) do
          Env.load_from_vault("secret/data/test")
        end

        assert_match(/Vault request failed with status 500/, error.message)
      end
    end
  end
end
