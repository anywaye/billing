# frozen_string_literal: true

module Harness
  # Applies one usage event exactly once. The wallet write, the idempotency
  # record and the response it replays are one transaction, and the unique index
  # on idempotency_keys is the authority under concurrent retries.
  class UsageIngestion
    ENDPOINT = "v1/harness/usage_events#create"

    Result = Data.define(:body, :replayed)

    def self.call(event:, principal:, digest:)
      new(event: event, principal: principal, digest: digest).call
    end

    def initialize(event:, principal:, digest:)
      @event = event
      @principal = principal
      @digest = digest
    end

    def call
      stored = IdempotencyKey.replay_for(endpoint: ENDPOINT, principal: @principal, key: @event.idempotency_key, digest: @digest)
      return replay(stored) if stored

      body = nil
      begin
        ApplicationRecord.transaction(joinable: false) do
          entry = if @event.credit?
            wallet.grant!(@event.quantity, reason: reason, metadata: metadata)
          else
            wallet.deduct!(@event.quantity, reason: reason, metadata: metadata)
          end
          body = serialize(entry)
          IdempotencyKey.remember(endpoint: ENDPOINT, principal: @principal, key: @event.idempotency_key, digest: @digest, status: 201, body: body.to_json)
        end
      rescue ActiveRecord::RecordNotUnique
        stored = IdempotencyKey.find_by!(endpoint: ENDPOINT, principal: @principal, key: @event.idempotency_key)
        raise IdempotencyKeyReused, @event.idempotency_key if stored.request_digest != @digest

        return replay(stored)
      end

      Result.new(body: body, replayed: false)
    end

    private
      def wallet
        Ask::Tokens.wallet_for(Account.new(@event.account_id))
      end

      def reason
        "harness." + @event.metric
      end

      def metadata
        {
          "run_id" => @event.run_id,
          "event_id" => @event.event_id,
          "metric" => @event.metric,
          "effect" => @event.effect,
          "idempotency_key" => @event.idempotency_key
        }
      end

      def serialize(entry)
        {
          id: entry.id,
          account_id: @event.account_id,
          run_id: @event.run_id,
          event_id: @event.event_id,
          metric: @event.metric,
          effect: @event.effect,
          quantity: @event.quantity,
          kind: entry.kind.to_s,
          balance: entry.balance,
          idempotency_key: @event.idempotency_key,
          created_at: entry.created_at
        }
      end

      def replay(stored)
        Result.new(body: JSON.parse(stored.response_body), replayed: true)
      end
  end
end
