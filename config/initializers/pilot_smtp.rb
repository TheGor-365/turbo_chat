# frozen_string_literal: true

if Rails.env.production?
  require Rails.root.join("lib/pilot_smtp")

  Rails.application.config.after_initialize do
    PilotSmtp.configure(Devise, ENV)
  end
end
