Pod::Spec.new do |s|
  s.name             = 'bivrotha'
  s.version          = '0.2.0'
  s.summary          = 'Bivrotha Flutter SDK: ships the App Store privacy manifest.'
  s.homepage         = 'https://bivrotha.com/docs'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Bivrotha' => 'sdk@bivrotha.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '12.0'
  s.swift_version    = '5.0'
  s.resource_bundles = { 'bivrotha_privacy' => ['Resources/PrivacyInfo.xcprivacy'] }
end
