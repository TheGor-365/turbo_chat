// Server-issued review identity only; never reconstruct a token or UUID on
// the client. These are ephemeral controller state, not saved preferences.
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

export function readPreparedSpendReview(data) {
  if (data?.provider_called !== false || data.budget_reserved !== false ||
      data.message_sent !== false || data.automatic_send_active !== false ||
      typeof data.prepared_review_token !== "string" ||
      data.prepared_review_token.length < 1 || data.prepared_review_token.length > 4096 ||
      typeof data.prepared_request_id !== "string" || !UUID.test(data.prepared_request_id)) {
    throw new Error("invalid_prepared_review")
  }
  return Object.freeze({token: data.prepared_review_token, requestId: data.prepared_request_id})
}
