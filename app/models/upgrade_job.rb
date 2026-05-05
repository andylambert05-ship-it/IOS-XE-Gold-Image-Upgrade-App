# app/models/upgrade_job.rb
class UpgradeJob < ApplicationRecord
  has_many :upgrade_job_devices, dependent: :destroy
  has_many :devices, through: :upgrade_job_devices
  has_many :audit_logs, dependent: :nullify

  validates :name,           presence: true
  validates :target_version, presence: true
  validates :image_source,   presence: true
  validates :upgrade_method, inclusion: { in: %w[install bundle] }

  STATUSES = %w[pending running completed failed cancelled].freeze
  validates :status, inclusion: { in: STATUSES }

  scope :recent, -> { order(created_at: :desc) }
  scope :active, -> { where(status: %w[pending running]) }

  def progress_pct
    return 0 if total_devices.zero?
    ((completed_devices + failed_devices).to_f / total_devices * 100).round
  end

  def duration
    return nil unless started_at
    ended = completed_at || Time.current
    seconds = (ended - started_at).to_i
    format("%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
  end

  def cancellable?
    %w[pending running].include?(status)
  end

  def summary
    "#{completed_devices} ok / #{failed_devices} failed / #{total_devices - completed_devices - failed_devices} pending"
  end
end

# app/models/upgrade_job_device.rb
class UpgradeJobDevice < ApplicationRecord
  belongs_to :upgrade_job
  belongs_to :device

  STATUSES = %w[pending queued running transferring activating verifying completed failed skipped].freeze
  validates :status, inclusion: { in: STATUSES }

  def append_log(line)
    update_column(:log, "#{log}#{Time.current.strftime('%H:%M:%S')} #{line}\n")
  end

  def duration
    return nil unless started_at
    ended = completed_at || Time.current
    ((ended - started_at) / 60).round(1)
  end
end

# app/models/gold_image.rb
class GoldImage < ApplicationRecord
  validates :platform, presence: true, uniqueness: true
  validates :version,  presence: true

  scope :sorted, -> { order(:platform) }

  # Match platform string like "C9300", "c9300", "catalyst9300"
  def self.for_platform(platform_str)
    return nil if platform_str.blank?
    normalized = platform_str.to_s.upcase.gsub(/[^A-Z0-9]/, "")
    where("UPPER(REPLACE(platform, '-', '')) = ?", normalized).first ||
      where("UPPER(platform) LIKE ?", "%#{normalized}%").first
  end

  # Curated Cisco Gold Star / Suggested Release data
  # Source: https://software.cisco.com/download/specialrelease
  # Update regularly or integrate with Cisco Software API
  BUILTIN_GOLD = {
    # Catalyst 9000 Series
    "C9200"  => { version: "17.09.05", train: "17.09", family: "Catalyst 9000" },
    "C9200L" => { version: "17.09.05", train: "17.09", family: "Catalyst 9000" },
    "C9300"  => { version: "17.09.05", train: "17.09", family: "Catalyst 9000" },
    "C9300L" => { version: "17.09.05", train: "17.09", family: "Catalyst 9000" },
    "C9300X" => { version: "17.09.05", train: "17.09", family: "Catalyst 9000" },
    "C9400"  => { version: "17.09.05", train: "17.09", family: "Catalyst 9000" },
    "C9500"  => { version: "17.09.05", train: "17.09", family: "Catalyst 9000" },
    "C9500H" => { version: "17.09.05", train: "17.09", family: "Catalyst 9000" },
    "C9600"  => { version: "17.09.05", train: "17.09", family: "Catalyst 9000" },
    "C9800"  => { version: "17.09.05", train: "17.09", family: "Catalyst 9000 WLC" },
    # ISR 4000 Series
    "ISR4321"  => { version: "17.09.05a", train: "17.09", family: "ISR 4000" },
    "ISR4331"  => { version: "17.09.05a", train: "17.09", family: "ISR 4000" },
    "ISR4351"  => { version: "17.09.05a", train: "17.09", family: "ISR 4000" },
    "ISR4431"  => { version: "17.09.05a", train: "17.09", family: "ISR 4000" },
    "ISR4451"  => { version: "17.09.05a", train: "17.09", family: "ISR 4000" },
    # ASR 1000 Series
    "ASR1001X"  => { version: "17.09.05a", train: "17.09", family: "ASR 1000" },
    "ASR1002X"  => { version: "17.09.05a", train: "17.09", family: "ASR 1000" },
    "ASR1006X"  => { version: "17.09.05a", train: "17.09", family: "ASR 1000" },
    # CSR 1000v / Catalyst 8000v
    "CSR1000V"  => { version: "17.09.05a", train: "17.09", family: "CSR/C8000v" },
    "C8000V"    => { version: "17.09.05a", train: "17.09", family: "CSR/C8000v" },
    # Catalyst 8000 Edge
    "C8200"  => { version: "17.09.05a", train: "17.09", family: "Catalyst 8000" },
    "C8300"  => { version: "17.09.05a", train: "17.09", family: "Catalyst 8000" },
    "C8500"  => { version: "17.09.05a", train: "17.09", family: "Catalyst 8000" },
  }.freeze

  def self.seed_builtins!
    BUILTIN_GOLD.each do |platform, info|
      find_or_initialize_by(platform: platform).tap do |g|
        g.assign_attributes(
          version:        info[:version],
          train:          info[:train],
          platform_family: info[:family],
          source:         "builtin",
          last_updated_at: Time.current
        )
        g.save!
      end
    end
  end
end

# app/models/audit_log.rb
class AuditLog < ApplicationRecord
  belongs_to :device,      optional: true
  belongs_to :upgrade_job, optional: true

  scope :recent, -> { order(created_at: :desc).limit(200) }

  def self.record(action:, actor: "system", device: nil, upgrade_job: nil, detail: nil, result: "success")
    create!(
      action:      action,
      actor:       actor,
      device:      device,
      upgrade_job: upgrade_job,
      detail:      detail,
      result:      result
    )
  end
end
