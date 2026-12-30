# Tells the frontend whether its INTERNAL_API_SECRET matches ours. Shown on the
# frontend's /api/health.
class Api::V1::CallerController < ApplicationController
  skip_before_action :require_auth

  def show
    render json: { trusted: Rack::Attack.from_frontend?(request) }
  end
end
