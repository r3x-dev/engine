# frozen_string_literal: true

module R3x
  module Env
    # R3x::Env is loaded during early boot (e.g. config/runtime_profile.rb),
    # before Rails autoloading is available. It therefore cannot depend on
    # R3x::Concerns::Logger, which lives under app/lib/. Vault logging uses
    # Rails.logger directly because it is only called once Rails is booted.
    INTERNAL_PREFIX = "R3X_".freeze
    BLANK_STRING = /\A[[:space:]]*\z/
    private_constant :BLANK_STRING

    def self.fetch(key)
      value = ENV[key]
      value unless BLANK_STRING.match?(value)
    end

    def self.fetch!(key)
      fetch(key) || raise(ArgumentError, "Missing #{key}")
    end

    # Intentionally not using ActiveModel::Type::Boolean.new.cast — it silently
    # returns true for any unrecognized value instead of raising, which would
    # silently accept typos in env vars (e.g. "fasle" → true). We want to fail
    # fast with a clear error for invalid input.
    def self.fetch_boolean(key, default = nil)
      parse_boolean(key, ENV[key], default)
    end

    def self.parse_boolean(key, value, default = nil)
      case value
      when true, "true", "1"
        true
      when false, "false", "0"
        false
      when nil, BLANK_STRING
        default
      else
        raise ArgumentError, "Invalid boolean for #{key}: #{value.inspect}"
      end
    end

    def self.present?(key)
      !fetch(key).nil?
    end

    def self.secure_fetch(key, prefix:)
      fetch!(validated_key(key, prefix:))
    end

    def self.validated_key(key, prefix:)
      key = key.to_s if key.is_a?(Symbol)
      raise ArgumentError, "Missing env key for #{prefix}" if key.blank?

      raise ArgumentError, "Env key must be a String or Symbol" unless key.is_a?(String)

      case prefix
      when String
        unless key == prefix.delete_suffix("_") || key.start_with?(prefix)
          raise ArgumentError, "Env key must be '#{prefix.delete_suffix("_")}' or start with '#{prefix}'"
        end

      when Regexp
        unless key.match?(prefix)
          raise ArgumentError, "Env key must match #{prefix}"
        end
      else
        raise ArgumentError, "prefix must be a String or Regexp, got #{prefix.class}"
      end

      -key
    end

    def self.load_from_vault(path)
      return {} if path.blank?

      unless R3x::Env.present?("R3X_VAULT_ADDR")
        Rails.logger.info("Vault auth not configured - skipping Vault")
        return {}
      end

      R3x::Client::HashiCorpVault.validate_auth_configuration!

      Rails.logger.info("Loading secrets from Vault: #{path}")
      secrets = R3x::Client::HashiCorpVault.read(path)
      reserved_key = secrets.each_key.find { |key| key.start_with?(INTERNAL_PREFIX) }
      if reserved_key
        raise "Vault secret key '#{reserved_key}' starts with reserved prefix '#{INTERNAL_PREFIX}'"
      end

      ENV.update(secrets.transform_values(&:to_s))
      Rails.logger.info("Loaded #{secrets.size} secrets from Vault")
      secrets.transform_values { true }
    end
  end
end
