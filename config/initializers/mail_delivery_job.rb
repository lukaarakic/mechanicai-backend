# The job arguments hold the recipient and a one-time sign-in or password reset
# link, which must not end up in the logs.
Rails.application.config.to_prepare do
  ActionMailer::MailDeliveryJob.log_arguments = false
end
