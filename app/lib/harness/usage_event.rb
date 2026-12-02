# frozen_string_literal: true

module Harness
  # One metered usage event from the hosted harness. The account is a claim the
  # caller already proved; this value object checks the event's own shape and
  # refuses a vocabulary this build does not know.
  class UsageEvent
    class Invalid < StandardError
      attr_reader :errors

      def initialize(errors)
        @errors = errors
        super("the harness usage event was refused")
      end
    end

    METRICS = %w[machine_minutes model_tokens].freeze
    EFFECTS = %w[debit credit].freeze
    IDENTIFIER = /\A[A-Za-z0-9][A-Za-z0-9._:-]{0,199}\z/.freeze

    KEY_PREFIX = "harness"

    attr_reader :account_id, :run_id, :event_id, :metric, :quantity, :effect

    def self.from(params:, idempotency_key:)
      failures = []
      account = string_field(params[:account_id], "account_id", failures)
      failures << failure("account_id", "invalid_format") unless account && Identifiers::UUID.match?(account)
      run = string_field(params[:run_id], "run_id", failures)
      event_id = string_field(params[:event_id], "event_id", failures)

      metric = params[:metric]
      failures << failure("metric", "not_included") unless METRICS.include?(metric)
      effect = params[:effect]
      failures << failure("effect", "not_included") unless EFFECTS.include?(effect)

      quantity = params[:quantity]
      failures << failure("quantity", "invalid_format") unless quantity.is_a?(Integer) && quantity.positive?

      expected = [ KEY_PREFIX, run, event_id ].join(":")
      if idempotency_key.nil?
        failures << failure("Idempotency-Key", "blank")
      elsif idempotency_key != expected
        failures << failure("Idempotency-Key", "invalid_format")
      end

      raise Invalid, failures if failures.any?

      new(account_id: account, run_id: run, event_id: event_id, metric: metric,
        quantity: quantity, effect: effect)
    end

    def self.string_field(value, field, failures)
      unless value.is_a?(String) && IDENTIFIER.match?(value)
        failures << failure(field, "invalid_format")
        return nil
      end
      value
    end
    private_class_method :string_field

    def self.failure(field, code)
      { "field" => field, "code" => code }
    end
    private_class_method :failure

    def initialize(account_id:, run_id:, event_id:, metric:, quantity:, effect:)
      @account_id = account_id
      @run_id = run_id
      @event_id = event_id
      @metric = metric
      @quantity = quantity
      @effect = effect
      freeze
    end

    def idempotency_key
      [ KEY_PREFIX, run_id, event_id ].join(":")
    end

    def credit?
      effect == "credit"
    end
  end
end
