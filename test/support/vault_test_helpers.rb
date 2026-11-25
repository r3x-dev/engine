# frozen_string_literal: true

require "base64"
require "tempfile"

module VaultTestHelpers
  def self.included(base)
    base.setup :prepare_vault_test_env
    base.teardown :cleanup_vault_test_env
  end

  private

  def prepare_vault_test_env
    reset_vault_singleton
  end

  def cleanup_vault_test_env
    WebMock.reset!
    reset_vault_singleton
  end

  def with_service_account_token(token)
    file = Tempfile.new("vault-kubernetes-token")
    file.write(token)
    file.flush

    yield file.path
  ensure
    file&.close!
  end

  def kubernetes_jwt(namespace:, service_account_name:)
    encode_jwt_payload({
      "sub"           => "system:serviceaccount:#{namespace}:#{service_account_name}",
      "kubernetes.io" => {
        "namespace"      => namespace,
        "serviceaccount" => {
          "name" => service_account_name,
        },
      },
    })
  end

  def encode_jwt_payload(payload)
    ["header", urlsafe_base64(payload.to_json), "signature"].join(".")
  end

  def urlsafe_base64(value)
    Base64.urlsafe_encode64(value, padding: false)
  end

  def reset_vault_singleton
    R3x::Client::HashiCorpVault.instance_variable_set(:@singleton__instance__, nil)
  end
end
