# db/schema.rb — run via: rails db:schema:load
# Individual migrations are in db/migrate/

# ============================================================
# MIGRATION: 001_create_devices.rb
# ============================================================
# class CreateDevices < ActiveRecord::Migration[7.1]
#   def change
#     create_table :devices do |t|
#       t.string  :name,           null: false
#       t.string  :hostname,       null: false   # IP or FQDN
#       t.integer :port,           default: 22
#       t.string  :platform,       null: false   # e.g. "C9300", "ISR4451"
#       t.string  :device_type,    null: false   # router | switch | wlc
#       t.string  :auth_method,    default: "password"  # password | key
#       t.string  :username,       null: false
#       t.string  :encrypted_password
#       t.string  :encrypted_password_iv
#       t.string  :encrypted_enable_secret
#       t.string  :encrypted_enable_secret_iv
#       t.string  :ssh_key_path
#       t.string  :current_version
#       t.string  :gold_version
#       t.string  :status,         default: "unknown"  # ok | outdated | unknown | unreachable
#       t.datetime :last_polled_at
#       t.text   :last_poll_output
#       t.string :site
#       t.text   :notes
#       t.timestamps
#     end
#     add_index :devices, :hostname
#     add_index :devices, :status
#     add_index :devices, :platform
#   end
# end

# ============================================================
# MIGRATION: 002_create_upgrade_jobs.rb
# ============================================================
# class CreateUpgradeJobs < ActiveRecord::Migration[7.1]
#   def change
#     create_table :upgrade_jobs do |t|
#       t.string   :name,          null: false
#       t.string   :target_version, null: false
#       t.string   :image_source,  null: false   # local_path or http url
#       t.string   :status,        default: "pending"
#       t.datetime :scheduled_at
#       t.datetime :started_at
#       t.datetime :completed_at
#       t.integer  :total_devices,  default: 0
#       t.integer  :completed_devices, default: 0
#       t.integer  :failed_devices,    default: 0
#       t.string   :upgrade_method, default: "install"  # install | bundle
#       t.boolean  :verify_after,   default: true
#       t.boolean  :reload_device,  default: true
#       t.timestamps
#     end
#   end
# end

# ============================================================
# MIGRATION: 003_create_upgrade_job_devices.rb
# ============================================================
# class CreateUpgradeJobDevices < ActiveRecord::Migration[7.1]
#   def change
#     create_table :upgrade_job_devices do |t|
#       t.references :upgrade_job,  null: false, foreign_key: true
#       t.references :device,       null: false, foreign_key: true
#       t.string  :status,          default: "pending"
#       t.string  :pre_version
#       t.string  :post_version
#       t.text    :log
#       t.string  :sidekiq_job_id
#       t.datetime :started_at
#       t.datetime :completed_at
#       t.string  :failure_reason
#       t.timestamps
#     end
#     add_index :upgrade_job_devices, [:upgrade_job_id, :device_id], unique: true
#   end
# end

# ============================================================
# MIGRATION: 004_create_gold_images.rb
# ============================================================
# class CreateGoldImages < ActiveRecord::Migration[7.1]
#   def change
#     create_table :gold_images do |t|
#       t.string :platform,     null: false  # e.g. "C9300", "C9500", "ISR4451"
#       t.string :platform_family              # e.g. "Catalyst 9000", "ISR 4000"
#       t.string :train                        # e.g. "17.09", "17.12"
#       t.string :version,      null: false   # full version string
#       t.string :image_filename
#       t.string :image_md5
#       t.string :image_sha512
#       t.date   :release_date
#       t.string :source                      # cisco_api | manual
#       t.datetime :last_updated_at
#       t.text   :notes
#       t.timestamps
#     end
#     add_index :gold_images, :platform, unique: true
#   end
# end

# ============================================================
# MIGRATION: 005_create_audit_logs.rb
# ============================================================
# class CreateAuditLogs < ActiveRecord::Migration[7.1]
#   def change
#     create_table :audit_logs do |t|
#       t.string     :action,     null: false
#       t.string     :actor
#       t.references :device,     foreign_key: true
#       t.references :upgrade_job, foreign_key: true
#       t.text       :detail
#       t.string     :result      # success | failure
#       t.timestamps
#     end
#   end
# end

# ============================================================
# MIGRATION: 006_create_cco_download_requests.rb
# ============================================================
# class CreateCcoDownloadRequests < ActiveRecord::Migration[7.1]
#   def change
#     create_table :cco_download_requests do |t|
#       t.string  :file_id,           null: false
#       t.string  :file_name,         null: false
#       t.integer :file_size_bytes
#       t.string  :expected_md5
#       t.string  :expected_sha512
#       t.string  :platform
#       t.string  :version
#       t.string  :status,            default: "pending"
#       t.string  :local_path
#       t.bigint  :downloaded_bytes,  default: 0
#       t.bigint  :total_bytes,       default: 0
#       t.integer :progress_pct,      default: 0
#       t.text    :error_message
#       t.string  :sidekiq_job_id
#       t.datetime :started_at
#       t.datetime :completed_at
#       t.timestamps
#     end
#     add_index :cco_download_requests, :status
#     add_index :cco_download_requests, :file_name
#   end
# end
