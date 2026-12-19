# 用 CocoaPods 的 xcodeproj gem 生成 Orbit.xcodeproj（在 Linux 上也能跑）。
# 用法：ruby tools/gen_xcodeproj.rb ios
require 'xcodeproj'
require 'fileutils'

root = File.expand_path(ARGV[0] || 'ios')
proj_path = File.join(root, 'Orbit.xcodeproj')
FileUtils.rm_rf(proj_path)
project = Xcodeproj::Project.new(proj_path)
project.root_object.attributes['LastUpgradeCheck'] = '1600'

target = project.new_target(:application, 'Orbit', :ios, '17.0')
# xcodeproj 默认会按某个固定 SDK 版本加 Foundation.framework，Swift 不需要它，去掉以免换 Xcode 版本后找不到
target.frameworks_build_phase.files.to_a.each do |bf|
  ref = bf.file_ref
  bf.remove_from_project
  ref.remove_from_project if ref
end
project.frameworks_group.remove_from_project if project.frameworks_group.children.empty?
group = project.main_group.new_group('Orbit', 'Orbit')

Dir.chdir(File.join(root, 'Orbit')) do
  Dir.glob('**/*.swift').sort.each do |f|
    sub = File.dirname(f)
    g = sub == '.' ? group : (group[sub] || group.new_group(sub, sub))
    ref = g.new_reference(File.basename(f))
    target.add_file_references([ref])
  end
  assets = group.new_reference('Assets.xcassets')
  target.add_resources([assets])
  group.new_reference('Info.plist')
end

target.build_configurations.each do |c|
  s = c.build_settings
  s['PRODUCT_NAME'] = 'Orbit'
  s['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.example.orbitremote'
  s['INFOPLIST_FILE'] = 'Orbit/Info.plist'
  s['GENERATE_INFOPLIST_FILE'] = 'NO'
  s['MARKETING_VERSION'] = '0.1.0'
  s['CURRENT_PROJECT_VERSION'] = '1'
  s['SWIFT_VERSION'] = '5.0'
  s['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
  s['TARGETED_DEVICE_FAMILY'] = '1,2'
  s['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'AppIcon'
  s['ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME'] = 'AccentColor'
  s['CODE_SIGN_STYLE'] = 'Automatic'
  s['DEVELOPMENT_TEAM'] = ''
  s['ENABLE_PREVIEWS'] = 'YES'
  s['LD_RUNPATH_SEARCH_PATHS'] = ['$(inherited)', '@executable_path/Frameworks']
  s['SUPPORTS_MACCATALYST'] = 'NO'
end

project.save

# 共享 scheme，命令行 xcodebuild 和 GitHub Actions 都要用
scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(target, nil, launch_target: true)
scheme.save_as(proj_path, 'Orbit', true)
puts "生成完成：#{proj_path}"
