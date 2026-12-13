appraise "mongoid_8.1" do
  gem "activerecord", "~> 7.2.3"
  gem "activerecord-jdbcsqlite3-adapter", "~> 72.1", platform: :jruby
  gem "jdbc-sqlite3", platform: :jruby
  gem "mongoid", "~> 8.1.0"
end

appraise "mongoid_9.0" do
  gem "activerecord", "~> 8.0.0"
  gem "activerecord-jdbcsqlite3-adapter", "~> 80.0.pre1", platform: :jruby
  gem "jdbc-sqlite3", platform: :jruby
  gem "mongoid", "~> 9.0.0"
end

appraise "mongoid_9.1" do
  gem "activerecord", "~> 8.1.0"
  gem "mongoid", "~> 9.1.0"
end

# Semantic Logger 6, which an application can upgrade to on its own while still on Rocket Job 7.3.
appraise "mongoid_9.1_semantic_logger_6" do
  gem "activerecord", "~> 8.1.0"
  gem "mongoid", "~> 9.1.0"
  gem "semantic_logger", "~> 6.0.0.beta1"
end
