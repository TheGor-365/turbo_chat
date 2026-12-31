# frozen_string_literal: true

if Rails.env.production?
  require Rails.root.join("lib/pilot_mailjet")

  Rails.application.config.after_initialize do
    case ENV.fetch("TURBO_CHAT_PILOT_MAIL_TRANSPORT", "smtp")
    when "smtp" then PilotSmtp.configure(Devise, ENV)
    when "mailjet" then PilotMailjet.configure(Devise, ENV)
    else Devise.mailer.perform_deliveries = false
    end
  end
end
