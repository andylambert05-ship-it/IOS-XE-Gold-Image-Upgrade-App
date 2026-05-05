# app/controllers/devices_controller.rb
class DevicesController < ApplicationController
  before_action :set_device, only: %i[show edit update destroy poll upgrade_form]

  def index
    @devices = Device.all
    @devices = @devices.where(site: params[:site])         if params[:site].present?
    @devices = @devices.where(platform: params[:platform]) if params[:platform].present?
    @devices = @devices.where(status: params[:status])     if params[:status].present?
    @devices = @devices.where("name LIKE ? OR hostname LIKE ?",
                               "%#{params[:q]}%", "%#{params[:q]}%") if params[:q].present?
    @devices = @devices.order(:name).page(params[:page]).per(50)

    @stats = {
      total:       Device.count,
      compliant:   Device.compliant.count,
      outdated:    Device.outdated.count,
      unreachable: Device.unreachable.count,
      unknown:     Device.where(status: "unknown").count
    }

    @sites     = Device.distinct.pluck(:site).compact.sort
    @platforms = Device.distinct.pluck(:platform).compact.sort

    respond_to do |format|
      format.html
      format.json { render json: @devices }
      format.csv  { send_data devices_csv, filename: "devices-#{Date.today}.csv" }
    end
  end

  def show
    @poll_history  = @device.audit_logs.where(action: "polled").recent.limit(10)
    @upgrade_history = @device.upgrade_jobs.recent.limit(5)
    @install_summary = nil
  end

  def new
    @device = Device.new(port: 22, auth_method: "password", device_type: "switch")
  end

  def create
    @device = Device.new(device_params)
    if @device.save
      AuditLog.record(action: "device_created", device: @device, detail: @device.hostname)
      redirect_to @device, notice: "Device '#{@device.name}' added successfully."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit; end

  def update
    if @device.update(device_params)
      AuditLog.record(action: "device_updated", device: @device)
      redirect_to @device, notice: "Device updated."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    name = @device.name
    @device.destroy
    AuditLog.record(action: "device_deleted", detail: name)
    redirect_to devices_url, notice: "Device '#{name}' removed."
  end

  # POST /devices/:id/poll
  def poll
    DevicePollJob.perform_later(@device.id)
    respond_to do |format|
      format.html { redirect_to @device, notice: "Poll job enqueued." }
      format.json { render json: { status: "queued" } }
      format.turbo_stream {
        render turbo_stream: turbo_stream.replace(
          "device_status_#{@device.id}",
          partial: "devices/polling_indicator"
        )
      }
    end
  end

  # POST /devices/poll_all
  def poll_all
    PollAllDevicesJob.perform_later(
      site:     params[:site],
      platform: params[:platform]
    )
    redirect_to devices_path, notice: "Bulk poll enqueued for all devices."
  end

  # GET /devices/import — CSV import form
  def import_form; end

  # POST /devices/import
  def import
    file = params[:file]
    unless file
      return redirect_to import_form_devices_path, alert: "No file selected."
    end

    imported = 0
    errors   = []

    CSV.foreach(file.path, headers: true) do |row|
      device = Device.new(
        name:        row["name"],
        hostname:    row["hostname"],
        platform:    row["platform"],
        device_type: row["device_type"] || "switch",
        username:    row["username"],
        password:    row["password"],
        site:        row["site"],
        port:        row["port"] || 22
      )

      if device.save
        imported += 1
      else
        errors << "#{row['hostname']}: #{device.errors.full_messages.join(', ')}"
      end
    end

    if errors.any?
      flash[:alert] = "Imported #{imported} devices with #{errors.count} errors: #{errors.first(3).join('; ')}"
    else
      flash[:notice] = "Successfully imported #{imported} devices."
    end

    redirect_to devices_path
  end

  private

  def set_device
    @device = Device.find(params[:id])
  end

  def device_params
    params.require(:device).permit(
      :name, :hostname, :port, :platform, :device_type,
      :auth_method, :username, :password, :enable_secret,
      :ssh_key_path, :site, :notes
    )
  end

  def devices_csv
    require "csv"
    CSV.generate(headers: true) do |csv|
      csv << %w[name hostname platform device_type site status current_version gold_version last_polled_at]
      Device.all.order(:name).each do |d|
        csv << [d.name, d.hostname, d.platform, d.device_type, d.site,
                d.status, d.current_version, d.gold_version,
                d.last_polled_at&.strftime("%Y-%m-%d %H:%M:%S")]
      end
    end
  end
end
