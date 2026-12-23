Pod::Spec.new do |s|
  s.name = 'GameCenter'
  s.version = '1.0.0'
  s.summary = 'Game Center support for Filling daily challenges'
  s.description = s.summary
  s.author = ''
  s.homepage = 'https://docs.expo.dev/modules/'
  s.platform = :ios, '16.4'
  s.source = { git: '' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'
  s.framework = 'GameKit'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.source_files = "**/*.{h,m,mm,swift,hpp,cpp}"
end
