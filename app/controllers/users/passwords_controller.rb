# frozen_string_literal: true

class Users::PasswordsController < Devise::PasswordsController
  # No production reset links or tokens until verified sender, HTTPS URLs and
  # end-to-end email delivery have been verified separately.
  prepend_before_action :deny_unverified_recovery!, only: %i[new create edit update]

  around_action :verify_pilot_link, only: %i[edit update]

  private

  def deny_unverified_recovery!
    return head :not_found unless DemoAccessPolicy.password_recovery_available?

    # In a configured pilot only the operator can initiate delivery.
    head :not_found if %w[new create].include?(action_name) && pilot_cohort.configured?
  end

  def verify_pilot_link
    return yield unless pilot_cohort.configured?

    source = action_name == "edit" ? params : params[:user]
    return head :not_found unless source.is_a?(ActionController::Parameters)

    raw = source[:reset_password_token]
    return head :not_found unless raw.is_a?(String) && raw.present?

    # Serialize consumption. Devise still performs the password update and
    # invalidates the token. Never accept a pre-lock token after a concurrent reset.
    User.transaction do
      digest = Devise.token_generator.digest(User, :reset_password_token, raw)
      account = User.lock.find_by(reset_password_token: digest)
      if account&.reset_password_period_valid? && PilotAccessLink.eligible?(account)
        response.set_header("Cache-Control", "no-store")
        response.set_header("Referrer-Policy", "no-referrer")
        yield
      else
        head :not_found
      end
    end
  end
end
