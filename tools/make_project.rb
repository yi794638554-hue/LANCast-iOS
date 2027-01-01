#!/usr/bin/env ruby
# 生成 LANCast.xcodeproj（不需要 Xcode，在任何装了 xcodeproj gem 的机器上都能跑）
require 'xcodeproj'
require 'fileutils'

root = File.expand_path('..', __dir__)
project_path = File.join(root, 'LANCast.xcodeproj')
FileUtils.rm_rf(project_path)

project = Xcodeproj::Project.new(project_path)
target = project.new_target(:application, 'LANCast', :ios, '16.0')

group = project.main_group.new_group('LANCast', 'LANCast')
%w[LANCastApp.swift ContentView.swift CastServer.swift H264Player.swift VideoView.swift].each do |name|
  file = group.new_file(name)
  target.add_file_references([file])
end
group.new_file('Info.plist')

target.build_configurations.each do |config|
  config.build_settings.merge!(
    'PRODUCT_BUNDLE_IDENTIFIER' => 'com.dsh.cast.ios',
    'PRODUCT_NAME' => 'LANCast',
    'INFOPLIST_FILE' => 'LANCast/Info.plist',
    'GENERATE_INFOPLIST_FILE' => 'NO',
    'CODE_SIGN_STYLE' => 'Automatic',
    'CODE_SIGN_IDENTITY' => 'Apple Development',
    'DEVELOPMENT_TEAM' => '',
    'SWIFT_VERSION' => '5.0',
    'SWIFT_EMIT_LOC_STRINGS' => 'NO',
    'TARGETED_DEVICE_FAMILY' => '1,2',
    'IPHONEOS_DEPLOYMENT_TARGET' => '16.0',
    'CURRENT_PROJECT_VERSION' => '1',
    'MARKETING_VERSION' => '1.0',
    'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/Frameworks'],
    'ENABLE_PREVIEWS' => 'YES'
  )
end

project.save

scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.set_launch_target(target)
scheme.save_as(project_path, 'LANCast', true)

puts "已生成 #{project_path}"
