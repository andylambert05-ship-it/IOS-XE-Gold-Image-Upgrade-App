# db/seeds.rb
puts "Seeding Gold Image data..."
GoldImage.seed_builtins!
puts "  Seeded #{GoldImage.count} gold image records"

# Optional: seed sample devices for development
if Rails.env.development?
  puts "\nSeeding sample devices (development only)..."
  sample_devices = [
    { name: "CORE-SW-01", hostname: "192.168.1.1",  platform: "C9300",   device_type: "switch",  site: "Station 1", username: "admin", password: "Cisco123!" },
    { name: "CORE-SW-02", hostname: "192.168.1.2",  platform: "C9300",   device_type: "switch",  site: "Station 1", username: "admin", password: "Cisco123!" },
    { name: "ACCESS-SW-01", hostname: "192.168.1.10", platform: "C9200",  device_type: "switch",  site: "Station 2", username: "admin", password: "Cisco123!" },
    { name: "EDGE-RTR-01", hostname: "192.168.1.254", platform: "ISR4451", device_type: "router", site: "HQ",       username: "admin", password: "Cisco123!" },
  ]

  sample_devices.each do |attrs|
    d = Device.find_or_initialize_by(hostname: attrs[:hostname])
    d.assign_attributes(attrs)
    d.save!
    d.sync_gold_version!
  end
  puts "  Seeded #{sample_devices.count} sample devices"
end
