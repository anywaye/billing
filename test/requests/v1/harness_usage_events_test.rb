require "test_helper"

class V1HarnessUsageEventsTest < ActionDispatch::IntegrationTest
  PATH = "/v1/harness/usage_events"
  ACCOUNT = TestSupport::TestIdentity::Account
  OTHER_ACCOUNT = TestSupport::TestIdentity::OtherAccount

  def usage_event(quantity: 7, metric: "machine_minutes", effect: "debit",
                  account_id: ACCOUNT, run_id: "run-1", event_id: "evt-1")
    {
      account_id: account_id,
      run_id: run_id,
      event_id: event_id,
      metric: metric,
      quantity: quantity,
      effect: effect
    }
  end

  def idempotency_key_for(body)
    "harness:#{body.fetch(:run_id)}:#{body.fetch(:event_id)}"
  end

  def post_usage(body, key: idempotency_key_for(body), headers: {})
    post PATH, params: body, as: :json,
      headers: auth_headers.merge({ "Idempotency-Key" => key }).merge(headers)
  end

  def wallet_for(account_id)
    Ask::Tokens.wallet_for(Account.new(account_id))
  end

  def harness_entries(account_id, metric: "machine_minutes")
    wallet_for(account_id).entries.select { |entry| entry.reason == "harness.#{metric}" }
  end

  test "a debit moves the named account's wallet and returns an integer ledger entry" do
    wallet_for(ACCOUNT).grant!(100, reason: "fixture")

    body = usage_event(quantity: 7)
    post_usage(body)

    assert_response :created
    assert_equal 93, json_body.fetch("balance")
    assert_equal 7, json_body.fetch("quantity")
    assert_equal "machine_minutes", json_body.fetch("metric")
    assert_equal "debit", json_body.fetch("effect")
    assert_equal ACCOUNT, json_body.fetch("account_id")
    assert_equal idempotency_key_for(body), json_body.fetch("idempotency_key")
    assert_instance_of Integer, json_body.fetch("balance")
    assert_equal 93, wallet_for(ACCOUNT).balance
    assert_equal 1, harness_entries(ACCOUNT).size
    assert_instance_of Integer, harness_entries(ACCOUNT).sole.amount
  end

  test "a credit adds tokens to the named account's wallet" do
    body = usage_event(quantity: 5, metric: "model_tokens", effect: "credit", event_id: "evt-credit")

    post_usage(body)

    assert_response :created
    assert_equal 5, json_body.fetch("balance")
    assert_equal "credit", json_body.fetch("effect")
    assert_equal 5, wallet_for(ACCOUNT).balance
    assert_equal 1, harness_entries(ACCOUNT, metric: "model_tokens").size
  end

  test "a replay with the same key and body does not move the wallet twice" do
    wallet_for(ACCOUNT).grant!(100, reason: "fixture")
    body = usage_event(quantity: 7)

    post_usage(body)
    assert_response :created
    first = json_body

    post_usage(body)
    assert_response :ok
    assert_equal "true", response.headers["Idempotency-Replayed"]
    assert_equal first, json_body
    assert_equal 93, wallet_for(ACCOUNT).balance
    assert_equal 1, harness_entries(ACCOUNT).size
  end

  test "an event naming another account is refused and neither wallet moves" do
    body = usage_event(account_id: OTHER_ACCOUNT)

    post_usage(body)

    assert_response :not_found
    assert_problem "not_found"
    assert_equal 0, wallet_for(ACCOUNT).balance
    assert_equal 0, wallet_for(OTHER_ACCOUNT).balance
  end

  test "a missing idempotency key is refused" do
    post PATH, params: usage_event, as: :json, headers: auth_headers

    assert_response :unprocessable_entity
    assert_problem "validation_failed"
    assert_includes problem_codes, "Idempotency-Key"
    assert_equal 0, wallet_for(ACCOUNT).balance
  end

  test "an idempotency key that does not match the event identity is refused" do
    post_usage(usage_event, key: "harness:run-1:evt-other")

    assert_response :unprocessable_entity
    assert_problem "validation_failed"
    assert_includes problem_codes, "Idempotency-Key"
    assert_equal 0, wallet_for(ACCOUNT).balance
  end

  test "a reused key with a different body is a conflict, not a second debit" do
    wallet_for(ACCOUNT).grant!(100, reason: "fixture")
    original = usage_event(quantity: 7)

    post_usage(original)
    assert_response :created

    post_usage(usage_event(quantity: 8))
    assert_response :conflict
    assert_problem "idempotency_key_reused"
    assert_equal 93, wallet_for(ACCOUNT).balance
    assert_equal 1, harness_entries(ACCOUNT).size
  end

  test "quantity is an integer, never a float or a decimal string" do
    [ 1.5, "7", nil ].each do |quantity|
      post_usage(usage_event(quantity: quantity, event_id: "evt-#{quantity.class}"))

      assert_response :unprocessable_entity
      assert_problem "validation_failed"
      assert_includes problem_codes, "quantity"
    end
    assert_empty wallet_for(ACCOUNT).entries
  end

  test "metric and effect are closed vocabularies" do
    post_usage(usage_event(metric: "cpu_seconds"))
    assert_response :unprocessable_entity
    assert_problem "validation_failed"
    assert_includes problem_codes, "metric"

    post_usage(usage_event(effect: "refund", event_id: "evt-refund"))
    assert_response :unprocessable_entity
    assert_problem "validation_failed"
    assert_includes problem_codes, "effect"

    assert_empty wallet_for(ACCOUNT).entries
  end

  test "all wrong fields are reported in one 422" do
    post_usage(usage_event(quantity: "7", metric: "cpu_seconds", effect: "refund"))

    assert_response :unprocessable_entity
    assert_equal %w[effect metric quantity], problem_codes.sort
    assert_empty wallet_for(ACCOUNT).entries
  end

  test "keys are scoped to the caller, so two accounts can use the same event identity" do
    wallet_for(ACCOUNT).grant!(10, reason: "fixture")
    wallet_for(OTHER_ACCOUNT).grant!(10, reason: "fixture")
    first = usage_event(quantity: 3)
    second = usage_event(quantity: 4, account_id: OTHER_ACCOUNT)

    post_usage(first)
    assert_response :created
    post_usage(second, headers: auth_headers(account_id: OTHER_ACCOUNT, subject: "user-other"))
    assert_response :created

    assert_equal 7, wallet_for(ACCOUNT).balance
    assert_equal 6, wallet_for(OTHER_ACCOUNT).balance
  end

  test "no token is a 401" do
    without_token!

    post PATH, params: usage_event, as: :json,
      headers: { "Idempotency-Key" => idempotency_key_for(usage_event) }

    assert_response :unauthorized
    assert_problem "unauthorized"
    assert_empty wallet_for(ACCOUNT).entries
  end
end
