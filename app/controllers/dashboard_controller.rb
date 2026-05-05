# app/controllers/dashboard_controller.rb
class DashboardController < ApplicationController
  def index
    @stats = {
      total:       Device.count,
      compliant:   Device.compliant.count,
      outdated:    Device.outdated.count,
      unreachable: Device.unreachable.count,
      unknown:     Device.where(status: "unknown").count
    }

    @compliance_pct = @stats[:total] > 0 ?
      (@stats[:compliant].to_f / @stats[:total] * 100).round : 0

    @by_platform = Device.group(:platform).count.sort_by { |_, c| -c }
    @by_site     = Device.group(:site).count.sort_by { |_, c| -c }
    @by_status   = Device.group(:status).count

    @outdated_devices = Device.outdated.order(:name).limit(10)
    @unreachable      = Device.unreachable.order(:name).limit(5)
    @recent_jobs      = UpgradeJob.recent.limit(5)
    @recent_logs      = AuditLog.recent.limit(20)
  end
end

# app/controllers/gold_images_controller.rb
class GoldImagesController < ApplicationController
  def index
    @gold_images = GoldImage.sorted
  end

  def edit
    @gold_image = GoldImage.find(params[:id])
  end

  def update
    @gold_image = GoldImage.find(params[:id])
    if @gold_image.update(gold_image_params)
      # Resync affected devices
      Device.where(platform: @gold_image.platform).find_each do |d|
        d.sync_gold_version!
        d.reload
        d.update_column(:status, d.compliant? ? "ok" : "outdated") unless d.status == "unreachable"
      end
      redirect_to gold_images_path, notice: "Gold image updated."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  # POST /gold_images/sync
  def sync
    SyncGoldImagesJob.perform_later
    redirect_to gold_images_path, notice: "Cisco API sync enqueued."
  end

  # POST /gold_images/seed
  def seed
    GoldImage.seed_builtins!
    redirect_to gold_images_path, notice: "Built-in gold image data seeded."
  end

  private

  def gold_image_params
    params.require(:gold_image).permit(:version, :platform_family, :train,
                                       :image_filename, :image_md5, :notes)
  end
end

# app/controllers/application_controller.rb
class ApplicationController < ActionController::Base
  before_action :set_nav_counts

  private

  def set_nav_counts
    @nav_outdated_count    = Device.outdated.count    rescue 0
    @nav_unreachable_count = Device.unreachable.count rescue 0
    @nav_active_jobs       = UpgradeJob.active.count  rescue 0
  end
end
