class GuestChatsController < ApplicationController
  layout "guest_chat"
  before_action :gate
  before_action :authenticate_user!, only: :link
  before_action :resolve_visit, except: :link
  rescue_from ActiveRecord::RecordNotFound, with: :unavailable

  def link
    return unavailable if current_user.guest_identity?
    @address = guest_chat_url(link: current_user.signed_id(purpose: :guest_chat, expires_in: 7.days))
  end

  def show
    @lines = @visit ? @visit.transcript : []
    @choice = GuestAssistantChoice.new(@visit).read if @visit
    return unless request.format.json?
    render json: {lines: @lines, choice: @choice}
  end

  def create
    return change_assistant if params.key?(:assistant)
    request_person = params[:contact] == "person"
    body = request_person ? t("guest.request_text") : params[:body]
    return head :unprocessable_entity unless body.is_a?(String) && body.present? &&
      body.length <= GuestVisit::MAX_TEXT

    GuestVisit.transaction do
      visit = @visit || GuestVisit.open_for!(@operator, @digest)
      visit.with_lock do
        visit.verify!
        # One opening request per conversation, even from concurrent tabs.
        next if request_person && visit.room.messages.exists?

        visit.room.messages.create!(user: visit.visitor, body: body.strip,
          ai_assisted: false, origin: "manual")
      end
    end
    redirect_to guest_chat_path(link: @link), status: :see_other
  end

  def destroy
    return unavailable unless @visit
    @visit.revoke!
    cookies.delete(@cookie, path: "/")
    redirect_to guest_chat_path(link: @link), status: :see_other
  end

  private

  def change_assistant
    return unavailable unless @visit
    return head :unprocessable_entity unless params[:confirmed] == "1"
    choice = GuestAssistantChoice.new(@visit).decide!(params[:assistant], params[:version])
    render json: {choice: choice}
  rescue GuestAssistantChoice::Conflict, AiWorkspace::Errors::ConsentRequired,
    AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::Unauthorized
    head :conflict
  end

  def unavailable
    render plain: "", status: :not_found
  end

  def gate
    response.headers["Cache-Control"] = "private, no-store"
    # Preserve Origin for same-site form CSRF checks without sending the
    # business URL to any other origin.
    response.headers["Referrer-Policy"] = "same-origin"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    unavailable unless GuestVisit.available?
  end

  def resolve_visit
    return unavailable if current_user
    @link = request.path_parameters.fetch(:link)
    @operator = User.find_signed(@link, purpose: :guest_chat)
    return unavailable unless @operator && !@operator.guest_identity?

    @cookie = "guest_chat_#{@operator.id}"
    key = cookies.encrypted[@cookie]
    if !key && request.get? && request.format.html?
      key = SecureRandom.hex(32)
      cookies.encrypted[@cookie] = {value: key, expires: GuestVisit::LIFETIME.from_now,
        httponly: true, secure: request.ssl?, same_site: :lax, path: "/"}
    end
    return unavailable unless key.present?
    @digest = Digest::SHA256.hexdigest("guest-chat/#{@operator.id}/#{key}")
    # An older tab must not read or post into a replacement browser visit.
    if !request.get? || request.format.json?
      binding = request.get? ? request.headers["X-Visit-Key"] : params[:visit_key]
      return unavailable unless binding == @digest
    end
    if request.post?
      enforce_request_limit(scope: "guest-write", identity: @digest, limit: 12)
      return if performed?
      enforce_request_limit(scope: "guest-ip", identity: request.remote_ip, limit: 30)
      return if performed?
      enforce_request_limit(scope: "guest-company", identity: @operator.id.to_s, limit: 120)
      return if performed?
    elsif request.get?
      enforce_request_limit(scope: "guest-read", identity: request.remote_ip, limit: 120)
      return if performed?
    end
    @visit = GuestVisit.find_by(operator: @operator, key_digest: @digest)
    unavailable if request.format.json? && !@visit
  end
end
