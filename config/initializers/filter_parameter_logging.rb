# Be sure to restart your server when you modify this file.

# Configure parameters to be filtered from the log file. Use this to limit dissemination of
# sensitive information. See the ActiveSupport::ParameterFilter documentation for supported
# notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :body, :attachments, :avatar, :email,
  :hint, :instruction, :preview, :source_token, :evidence_query, :goal, :consent,
  # AI inputs and provenance may contain private unsent drafts or source metadata.
  :draft, :answer, :ai_source, :ai_proof, :context_token, :knowledge, :automation
]
