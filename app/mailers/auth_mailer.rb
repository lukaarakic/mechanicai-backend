# Emails sent by Rodauth (see RodauthMain). The HTML templates are complete
# documents, so they don't use the shared mailer layout.
class AuthMailer < ApplicationMailer
  layout false

  def verify_account(to:, from:, link:)
    @link = link
    mail(to: to, from: from, subject: "Verify your email for DashClue")
  end

  def reset_password(to:, from:, link:)
    @link = link
    mail(to: to, from: from, subject: "Reset your DashClue password")
  end
end
