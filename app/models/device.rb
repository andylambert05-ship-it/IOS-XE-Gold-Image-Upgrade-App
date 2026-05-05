# app/models/device.rb
class Device < ApplicationRecord
  # ---------------------------------------------------------------------------
  # Encrypted credential storage (attr_encrypted gem)
  # Set ENCRYPTION_KEY env var to a 32-byte random string in production
  # ---------------------------------------------------------------------------
  attr_encrypted :password,
                 key: -> { ENV.fetch("ENCRYPTION_KEY") { "CHANGE_ME_32_byte_dev_key_only!!" } }
  attr_encrypted :enable_secret,
                 key: -> { ENV.fetch("ENCRYPTION_KEY") { "CHANGE_ME_32_byte_dev_key_only!!" } }

  # ---------------------------------------------------------------------------
  # Associations
  # ---------------------------------------------------------------------------
  has_many :upgrade_job_devices, dependent: :destroy
  has_many :upgrade_jobs, through: :upgrade_job_devices
  has_many :audit_logs, dependent: :nullify

  # ---------------------------------------------------------------------------
  # Validations
  # ---------------------------------------------------------------------------
  validates :name,        presence: true
  validates :hostname,    presence: true
  validates :platform,    presence: true
  validates :device_type, presence: true, inclusion: { in: %w[router switch wlc] }
  validates :username,    presence: true
  validates :auth_method, inclusion: { in: %w[password key] }
  validates :port,        numericality: { only_integer: true, in: 1..65_535 }

  # ---------------------------------------------------------------------------
  # Enums / scopes
  # ---------------------------------------------------------------------------
  scope :outdated,     -> { where(status: "outdated") }
  scope :compliant,    -> { where(status: "ok") }
  scope :unreachable,  -> { where(status: "unreachable") }
  scope :by_site,      ->(site) { where(site: site) }
  scope :by_platform,  ->(pf) { where(platform: pf) }

  # ---------------------------------------------------------------------------
  # Instance helpers
  # ---------------------------------------------------------------------------
  def compliant?
    current_version.present? && gold_version.present? &&
      current_version.strip == gold_version.strip
  end

  def compliance_status
    return "unknown"      if current_version.blank?
    return "no_gold"      if gold_version.blank?
    compliant? ? "ok" : "outdated"
  end

  def status_badge_class
    {
      "ok"          => "badge-success",
      "outdated"    => "badge-warning",
      "unreachable" => "badge-danger",
      "unknown"     => "badge-secondary"
    }.fetch(status, "badge-secondary")
  end

  def to_s
    "#{name} (#{hostname})"
  end

  # Refresh gold_version from GoldImage table
  def sync_gold_version!
    gold = GoldImage.for_platform(platform)
    update_column(:gold_version, gold&.version)
  end
end
