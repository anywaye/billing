# frozen_string_literal: true

module V1
  module Harness
    class UsageEventsController < BaseController
      rescue_from ::Harness::UsageEvent::Invalid, with: :render_invalid_event
      rescue_from Ask::Tokens::InsufficientTokens, with: :render_insufficient_tokens

      def create
        event = ::Harness::UsageEvent.from(
          params: params,
          idempotency_key: request.headers["Idempotency-Key"].presence
        )
        raise ActiveRecord::RecordNotFound unless event.account_id == current_account_id

        result = ::Harness::UsageIngestion.call(
          event: event,
          principal: current_principal.idempotency_principal,
          digest: Digest::SHA256.hexdigest(request.raw_post.to_s)
        )
        response.headers[IdempotentRequests::REPLAYED_HEADER] = "true" if result.replayed
        render json: result.body, status: result.replayed ? :ok : :created
      end

      private
        def render_invalid_event(exception)
          failures = exception.errors.map do |error|
            field = error.fetch("field")
            ProblemResponses::Failure.new(field: field, code: error.fetch("code"), message: "#{field} is not valid")
          end
          render_problem(:validation_failed, detail: describe(failures), errors: failures.map(&:as_error))
        end

        def render_insufficient_tokens(exception)
          render_problem(:insufficient_tokens, detail: "Insufficient tokens: need " + exception.required.to_s + ", have " + exception.available.to_s + ".")
        end
    end
  end
end
