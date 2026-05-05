# app/controllers/upgrade_jobs_controller.rb
class UpgradeJobsController < ApplicationController
  before_action :set_job, only: %i[show destroy cancel]

  def index
    @jobs = UpgradeJob.recent.page(params[:page]).per(20)
  end

  def show
    @job_devices = @job.upgrade_job_devices
                       .includes(:device)
                       .order(Arel.sql("CASE status " \
                                       "WHEN 'running' THEN 0 " \
                                       "WHEN 'queued' THEN 1 " \
                                       "WHEN 'failed' THEN 2 " \
                                       "WHEN 'completed' THEN 3 " \
                                       "ELSE 4 END"))
  end

  def new
    @job        = UpgradeJob.new(upgrade_method: "install", verify_after: true, reload_device: true)
    @devices    = Device.order(:name)
    @gold_images = GoldImage.sorted
  end

  def create
    @job = UpgradeJob.new(job_params)

    device_ids = params[:device_ids]&.reject(&:blank?)&.map(&:to_i)
    if device_ids.blank?
      @devices     = Device.order(:name)
      @gold_images = GoldImage.sorted
      @job.errors.add(:base, "Select at least one device")
      return render :new, status: :unprocessable_entity
    end

    ActiveRecord::Base.transaction do
      @job.total_devices = device_ids.size
      @job.status        = "pending"
      @job.save!

      device_ids.each do |did|
        @job.upgrade_job_devices.create!(device_id: did, status: "pending")
      end
    end

    AuditLog.record(
      action:      "upgrade_job_created",
      upgrade_job: @job,
      detail:      "#{device_ids.size} devices → #{@job.target_version}"
    )

    if params[:start_now] == "1"
      start_upgrade_jobs!(@job)
      redirect_to @job, notice: "Upgrade job created and started."
    else
      redirect_to @job, notice: "Upgrade job '#{@job.name}' saved. Click 'Start' when ready."
    end
  end

  # POST /upgrade_jobs/:id/start
  def start
    @job = UpgradeJob.find(params[:id])
    if @job.status == "pending"
      start_upgrade_jobs!(@job)
      redirect_to @job, notice: "Upgrade started on #{@job.total_devices} devices."
    else
      redirect_to @job, alert: "Job is not in pending state."
    end
  end

  # POST /upgrade_jobs/:id/cancel
  def cancel
    if @job.cancellable?
      @job.update!(status: "cancelled")
      AuditLog.record(action: "upgrade_cancelled", upgrade_job: @job)
      redirect_to @job, notice: "Job cancelled."
    else
      redirect_to @job, alert: "Job cannot be cancelled in its current state."
    end
  end

  def destroy
    @job.destroy
    redirect_to upgrade_jobs_path, notice: "Job deleted."
  end

  private

  def set_job
    @job = UpgradeJob.find(params[:id])
  end

  def job_params
    params.require(:upgrade_job).permit(
      :name, :target_version, :image_source,
      :upgrade_method, :verify_after, :reload_device,
      :scheduled_at
    )
  end

  def start_upgrade_jobs!(job)
    job.update!(status: "running", started_at: Time.current)
    job.upgrade_job_devices.where(status: "pending").each do |ujd|
      DeviceUpgradeJob.perform_later(ujd.id)
    end
  end
end
