# frozen_string_literal: true

class Users::SessionsController < Devise::SessionsController
  before_action :limit_login_attempts, only: :create
  # before_action :configure_sign_in_params, only: [:create]

  # GET /resource/sign_in
  # def new
  #   super
  # end

  # POST /resource/sign_in
  # def create
  #   super
  # end

  # DELETE /resource/sign_out
  def destroy
    actor = current_user
    if actor
      # Persist revocation before publishing the anonymous response. A late
      # response with the old encrypted CookieStore session cannot reauthorize.
      RevokedLoginSession.revoke!(session: request.session, user: actor)
      ActionCable.server.remote_connections.where(current_user: actor).disconnect
      actor.update(status: User.statuses[:offline])
    end
    super
  end

  private

  def limit_login_attempts
    enforce_request_limit(scope: "session-login", limit: 10, period: 10.minutes, identity: "ip:#{request.remote_ip}")
  end

  # protected

  # If you have extra params to permit, append them to the sanitizer.
  # def configure_sign_in_params
  #   devise_parameter_sanitizer.permit(:sign_in, keys: [:attribute])
  # end
end
